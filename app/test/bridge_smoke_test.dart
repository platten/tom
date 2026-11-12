// End-to-end smoke test: Flutter test VM + the freshly built debug dylib.
// Run `cargo build -p tom-bridge` first (the repo-root Makefile-less ritual).
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tom/src/rust/api.dart';
import 'package:tom/src/rust/api/mirrors.dart';
import 'package:tom/src/rust/frb_generated.dart';

String _two(int n) => n.toString().padLeft(2, '0');

// UTC stamp like 20270601T140000Z.
String _icsStamp(DateTime utc) =>
    '${utc.year}${_two(utc.month)}${_two(utc.day)}'
    'T${_two(utc.hour)}${_two(utc.minute)}00Z';

// The ICS carries whatever start the caller computed — a pinned DTSTART
// was this suite's one wall-clock landmine: with the event written at
// 20261112T100000Z, `next_event_for_person` (which filters against
// Utc::now()) answered honestly once the real clock passed it, and the
// round trip that had been green since writing turned deterministically
// red at 10:00 UTC on the very date it hardcoded. Three days out is what
// every other feed fixture in this suite already does.
String _icsAt(DateTime start) => '''
BEGIN:VCALENDAR
VERSION:2.0
PRODID:-//tom//smoke//EN
BEGIN:VEVENT
UID:evt-1@tom.test
DTSTART:${_icsStamp(start)}
DTEND:${_icsStamp(start.add(const Duration(minutes: 30)))}
SUMMARY:1:1 Alice
ATTENDEE;CN=Alice:mailto:alice@example.com
END:VEVENT
END:VCALENDAR
''';

void main() {
  setUpAll(() async {
    // `flutter test` runs with cwd = package root; dyld does not resolve
    // relative paths against cwd, so hand it an absolute one.
    final dylib = File(
      '${Directory.current.path}/../target/debug/libtom_bridge.dylib',
    ).absolute;
    await RustLib.init(
      externalLibrary: ExternalLibrary.open(dylib.path),
    );
  });

  group('bridge round trips', () {
    late Tom tom;
    setUp(() => tom = Tom.openInMemory());
    tearDown(() => tom.dispose());

    test('person draft fields survive the wire, dates stay UTC midnight', () {
      final alice = tom.createPerson(
        draft: PersonDraft(
          name: 'Alice',
          email: 'alice@example.com',
          cadence: Cadence.weekly,
          cadenceAnchor: DateTime.utc(2026, 10, 1),
          notes: 'prefers afternoons',
        ),
      );
      expect(alice.id, greaterThan(0));
      expect(alice.cadence, Cadence.weekly);
      expect(alice.cadenceAnchor, DateTime.utc(2026, 10, 1));
      expect(alice.isArchived, isFalse);
      expect(alice.createdAt.isUtc, isTrue);
      expect(tom.findPersonByName(name: 'ALICE'), alice.id);

      final renamed = tom.updatePerson(
        id: alice.id,
        draft: PersonDraft(
          name: 'Alice B.',
          cadence: Cadence.biweekly,
          notes: '',
        ),
      );
      expect(renamed.name, 'Alice B.');
      expect(renamed.cadence, Cadence.biweekly);
      expect(renamed.email, isNull);
    });

    test('meeting creates its action items and feeds last-date + due report',
        () {
      final alice = tom.createPerson(
        draft: PersonDraft(
          name: 'Alice',
          cadence: Cadence.weekly,
          cadenceAnchor: DateTime.utc(2026, 10, 1),
          notes: '',
        ),
      );
      final meeting = tom.createMeeting(
        draft: MeetingDraft(
          personId: alice.id,
          occurredAt: DateTime.utc(2026, 11, 1, 10, 0),
          summary: 'Sync',
          notesMd: 'Reviewed the revenue deck',
          newActionItems: ['Review deck', 'Book offsite'],
        ),
      );
      expect(meeting.occurredAt, DateTime.utc(2026, 11, 1, 10, 0));
      expect(tom.listOpenItemsForPerson(personId: alice.id), hasLength(2));
      expect(tom.lastMeetingDate(personId: alice.id),
          DateTime.utc(2026, 11, 1));

      final due = tom.dueReport(today: DateTime.utc(2026, 11, 9));
      expect(due, hasLength(1));
      expect(due.single.name, 'Alice');
      expect(due.single.lastMet, DateTime.utc(2026, 11, 1));
      expect(due.single.dueOn, DateTime.utc(2026, 11, 8));
    });

    test('item lifecycle: complete, reopen, carry', () {
      final alice = tom.createPerson(
        draft: PersonDraft(name: 'Alice', cadence: Cadence.none, notes: ''),
      );
      final item =
          tom.createItem(personId: alice.id, text: 'Send contract');
      expect(item.status, ItemStatus.open);

      expect(tom.completeItem(id: item.id).status, ItemStatus.done);
      expect(() => tom.completeItem(id: item.id), throwsA(anything));
      expect(tom.reopenItem(id: item.id).status, ItemStatus.open);

      final clone = tom.carryItem(id: item.id);
      expect(clone.carryCount, 1);
      expect(clone.status, ItemStatus.open);
      expect(tom.getItem(id: item.id).status, ItemStatus.carried);
      expect(tom.openItemCount(personId: alice.id), 1);
    });

    test('search returns ranked hits with highlighted snippets', () {
      final alice = tom.createPerson(
        draft: PersonDraft(name: 'Alice', cadence: Cadence.none, notes: ''),
      );
      tom.createMeeting(
        draft: MeetingDraft(
          personId: alice.id,
          occurredAt: DateTime.utc(2026, 11, 1, 9, 0),
          summary: 'Coffee chat',
          notesMd: '',
          newActionItems: const [],
        ),
      );
      final hits = tom.search(query: 'cof', limit: 20);
      expect(hits.meetings, hasLength(1));
      expect(hits.meetings.single.snippet, contains('<mark>Coffee</mark>'));
      expect(tom.search(query: 'zzz-miss', limit: 20).meetings, isEmpty);
      expect(() => tom.search(query: '   ', limit: 20), throwsA(anything));
    });

    test('feed sync parses ICS and matches attendees to people', () {
      final alice = tom.createPerson(
        draft: PersonDraft(
          name: 'Alice',
          email: 'alice@example.com',
          cadence: Cadence.none,
          notes: '',
        ),
      );
      // One clock read feeds the fixture and the expectation alike — the
      // same discipline that retired the double-read restore tests on the
      // Rust side. Truncated to the minute because _icsStamp drops finer
      // than minutes; three days out, so it stays inside the upcoming
      // window whenever this suite runs.
      final now = DateTime.now().toUtc();
      final start = DateTime.utc(now.year, now.month, now.day, now.hour, now.minute)
          .add(const Duration(days: 3));
      final outcome = tom.syncFeed(
        label: 'Work',
        kind: FeedSourceKind.url,
        source: 'https://caldav.example/alice.ics',
        icsText: _icsAt(start),
      );
      expect(outcome.feedId, greaterThan(0));
      expect(outcome.report.inserted, 1);
      expect(outcome.report.updated, 0);
      expect(tom.getFeed(id: outcome.feedId).label, 'Work');

      final next = tom.nextEventForPerson(personId: alice.id);
      expect(next?.uid, 'evt-1@tom.test');
      expect(next?.startAt, start);
    });

    test('core errors surface as Dart exceptions', () {
      expect(
        () => tom.getPerson(id: 999999),
        throwsA(predicate((Object? e) => e.toString().contains('999999'))),
      );
    });
  });
}
