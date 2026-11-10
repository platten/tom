// The schedule: what makes a feed due, and what a pass does with the answer it
// got. Timers here run on flutter_test's fake clock, while the *stamps* are real
// clock values — so staleness is planted through `markFeedChecked(at:)` instead
// of waited out, and what the timers are held to prove is only that a pass ran.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tom/feed_fetch.dart';
import 'package:tom/feed_refresh.dart';
import 'package:tom/src/rust/api.dart';
import 'package:tom/src/rust/api/mirrors.dart';
import 'package:tom/src/rust/frb_generated.dart';
import 'package:tom/ui/common.dart';
import 'package:tom/ui/home_screen.dart';

String stamp(DateTime d) {
  final u = d.toUtc();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${u.year}${two(u.month)}${two(u.day)}'
      'T${two(u.hour)}${two(u.minute)}${two(u.second)}Z';
}

String ics(String summary, DateTime start, {String uid = 'e1@refresh'}) => [
      'BEGIN:VCALENDAR',
      'BEGIN:VEVENT',
      'UID:$uid',
      'SUMMARY:$summary',
      'DTSTART:${stamp(start)}',
      'END:VEVENT',
      'END:VCALENDAR',
    ].join('\r\n');

CalendarFeed feed({
  int id = 1,
  String label = 'Work',
  FeedSourceKind kind = FeedSourceKind.url,
  String source = 'https://x/work.ics',
  DateTime? lastSyncAt,
  DateTime? lastCheckedAt,
}) => CalendarFeed(
  id: id,
  label: label,
  sourceKind: kind,
  source: source,
  etag: null,
  lastSyncAt: lastSyncAt,
  lastCheckedAt: lastCheckedAt,
);

void main() {
  setUpAll(() async {
    final dylib = File(
      '${Directory.current.path}/../target/debug/libtom_bridge.dylib',
    ).absolute;
    await RustLib.init(externalLibrary: ExternalLibrary.open(dylib.path));
  });

  group('FeedRefreshPolicy', () {
    const policy = FeedRefreshPolicy(interval: Duration(hours: 1));
    final now = DateTime.utc(2026, 11, 9, 12);

    test('a feed nobody has ever asked is due', () {
      expect(policy.isDue(feed(), now), isTrue);
    });

    test('the check stamp decides, not the sync stamp', () {
      // A server that has answered 304 for a month: the content is old news and
      // the asking is recent, which is the case a sync stamp alone cannot tell
      // apart from a feed nobody has touched since.
      final quiet = feed(
        lastSyncAt: now.subtract(const Duration(days: 30)),
        lastCheckedAt: now.subtract(const Duration(minutes: 5)),
      );
      expect(policy.isDue(quiet, now), isFalse);
    });

    test('an hour of quiet is due, 59 minutes is not', () {
      expect(
        policy.isDue(
          feed(lastCheckedAt: now.subtract(const Duration(minutes: 59))),
          now,
        ),
        isFalse,
      );
      expect(
        policy.isDue(
          feed(lastCheckedAt: now.subtract(const Duration(hours: 1))),
          now,
        ),
        isTrue,
      );
    });

    test('a pasted file is never due, however old it is', () {
      final pasted = feed(kind: FeedSourceKind.file, source: '/tmp/work.ics');
      expect(policy.dueAmong([feed(), pasted], now).map((f) => f.label), ['Work']);
      expect(policy.dueAmong([pasted], now), isEmpty);
    });

    test('the stored number and the schedule are the same choice', () {
      // Rust keeps minutes, this keeps a Duration, and this is the one place they
      // are tied together — so it is the place a drift between the two would show
      // up, and the reason both directions are asserted.
      expect(FeedRefreshPolicy.stored(60).interval, const Duration(hours: 1));
      expect(FeedRefreshPolicy.stored(90).storedMinutes, 90);
      expect(FeedRefreshPolicy.stored(1).storedMinutes, 1);
      // What an untouched database answers is the hour every earlier build ran.
      expect(const FeedRefreshPolicy().storedMinutes, 60);
      expect(FeedRefreshPolicy.stored(null).scheduled, isFalse);
      expect(FeedRefreshPolicy.stored(null).storedMinutes, isNull);
      expect(FeedRefreshPolicy.stored(15).scheduled, isTrue);
    });

    test('a switched-off schedule makes nothing due', () {
      final off = FeedRefreshPolicy.stored(null);
      // The oldest feed there is, and one nobody has ever asked: the rule that
      // would call both due answers "not due" when there is no interval at all.
      expect(
        off.isDue(
          feed(lastCheckedAt: now.subtract(const Duration(days: 9))),
          now,
        ),
        isFalse,
      );
      expect(off.isDue(feed(), now), isFalse);
      expect(off.dueAmong([feed()], now), isEmpty);
    });
  });

  testWidgets('the pass after launch fetches a feed nobody has asked yet',
      (tester) async {
    final tom = Tom.openInMemory();
    final start = todayUtc().add(const Duration(days: 3));
    tom.syncFeed(
      label: 'Work',
      kind: FeedSourceKind.url,
      source: 'https://x/work.ics',
      icsText: ics('Kickoff', start),
    );
    final sent = <String?>[];
    final feeds = FeedRefresher(
      tom: tom,
      fetcher: FeedFetcher(
        client: MockClient((req) async {
          sent.add(req.headers['If-None-Match']);
          return http.Response(
            ics('1:1 Work', start.add(const Duration(days: 1))),
            200,
            headers: {'etag': '"v2"'},
          );
        }),
      ),
    );

    feeds.start();
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    // Not yet: the startup delay is what keeps the first frame from waiting on a
    // fetch, and nothing has been fetched by the time the frame is up.
    expect(sent, isEmpty);

    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    expect(sent, [null]);
    // The same UID updated in place, the etag stored for next time, and the
    // attempt recorded — so the next pass has a reason to wait.
    expect(tom.upcomingEvents(withinDays: 14).map((e) => e.summary), ['1:1 Work']);
    expect(tom.listFeeds().single.etag, '"v2"');
    expect(tom.listFeeds().single.lastCheckedAt, isNotNull);
    feeds.dispose();
  });

  testWidgets('a tick runs a pass and leaves fresh feeds alone', (tester) async {
    final tom = Tom.openInMemory();
    final start = todayUtc().add(const Duration(days: 3));
    final work = tom.syncFeed(
      label: 'Work',
      kind: FeedSourceKind.url,
      source: 'https://x/work.ics',
      icsText: ics('Kickoff', start),
    );
    // A file feed, never checked, sits alongside the URL feed: the interval must
    // not turn it into something with a source to ask.
    tom.syncFeed(
      label: 'Pasted',
      kind: FeedSourceKind.file,
      source: '/tmp/work.ics',
      icsText: ics('Pasted', start, uid: 'p@refresh'),
    );
    var asks = 0;
    final feeds = FeedRefresher(
      tom: tom,
      policy: const FeedRefreshPolicy(
        interval: Duration(seconds: 1),
        startupDelay: Duration.zero,
      ),
      fetcher: FeedFetcher(
        client: MockClient((req) async {
          asks++;
          return http.Response(ics('Kickoff', start), 200);
        }),
      ),
    );

    // The URL feed was asked a moment ago, so nothing here is due.
    tom.markFeedChecked(id: work.feedId, at: DateTime.now().toUtc());
    feeds.start();
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    // Several ticks' worth of fake time, in one step.
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();

    // Passes ran — that is what the schedule is for — and asked nobody.
    expect(feeds.lastPassAt, isNotNull);
    expect(asks, 0);
    feeds.dispose();
  });

  testWidgets('asking once is enough to make a feed fresh again', (tester) async {
    final tom = Tom.openInMemory();
    final start = todayUtc().add(const Duration(days: 3));
    final work = tom.syncFeed(
      label: 'Work',
      kind: FeedSourceKind.url,
      source: 'https://x/work.ics',
      icsText: ics('Kickoff', start),
    );
    final sent = <String?>[];
    final feeds = FeedRefresher(
      tom: tom,
      fetcher: FeedFetcher(
        client: MockClient((req) async {
          sent.add(req.headers['If-None-Match']);
          return http.Response(ics('1:1 Work', start), 200, headers: {'etag': '"v2"'});
        }),
      ),
    );

    final first = await feeds.refreshPass();
    expect(first.single.line, 'Work: 0 inserted, 1 updated');
    expect(first.single.failed, isFalse);

    // Straight after that the feed is not due, so a second pass says nothing —
    // which is the whole difference between a schedule and a loop.
    expect(await feeds.refreshPass(), isEmpty);
    expect(sent, hasLength(1));

    // An hour of quiet is stale again, and the second ask is conditional.
    tom.markFeedChecked(
      id: work.feedId,
      at: DateTime.now().toUtc().subtract(const Duration(hours: 2)),
    );
    await feeds.refreshPass();
    expect(sent, [null, '"v2"']);

    // Force is the button's answer to the same question: due or not, fetch.
    await feeds.refreshPass(force: true);
    expect(sent, hasLength(3));
    feeds.dispose();
  });

  testWidgets('a dead feed is kept, complained about, and forgotten when it heals',
      (tester) async {
    final tom = Tom.openInMemory();
    final start = todayUtc().add(const Duration(days: 3));
    tom.syncFeed(
      label: 'A',
      kind: FeedSourceKind.url,
      source: 'https://x/a.ics',
      icsText: ics('A old', start, uid: 'a@refresh'),
    );
    // A day later than A's, so that "which event came first" has one answer.
    tom.syncFeed(
      label: 'B',
      kind: FeedSourceKind.url,
      source: 'https://x/b.ics',
      icsText: ics('B old', start.add(const Duration(days: 1)), uid: 'b@refresh'),
    );
    var aIsBroken = true;
    final fetched = <String>[];
    final feeds = FeedRefresher(
      tom: tom,
      fetcher: FeedFetcher(
        client: MockClient((req) async {
          fetched.add(req.url.path);
          if (req.url.path.endsWith('/b.ics')) {
            return http.Response(
              ics('B new', start.add(const Duration(days: 1)), uid: 'b@refresh'),
              200,
            );
          }
          return aIsBroken
              ? http.Response('nope', 500)
              : http.Response(ics('A new', start, uid: 'a@refresh'), 200);
        }),
      ),
    );

    final attempts = await feeds.refreshPass();
    // One dead URL did not stop the other: reporting the failure and carrying on
    // are both needed, since the alternative is leaving B stale forever.
    expect(fetched, ['/a.ics', '/b.ics']);
    expect(attempts.map((a) => a.line), [
      'A: feed https://x/a.ics responded with HTTP 500',
      'B: 0 inserted, 1 updated',
    ]);

    // A failure leaves the events it could not improve alone, and is the one
    // thing the home screen will say about it.
    expect(tom.upcomingEvents(withinDays: 14).map((e) => e.summary), [
      'A old',
      'B new',
    ]);
    expect(feeds.problems.single.label, 'A');
    expect(feeds.problems.single.message, contains('HTTP 500'));
    // Asked, and learned nothing — still an ask, so the next pass waits.
    expect(tom.listFeeds().firstWhere((f) => f.label == 'A').lastCheckedAt, isNotNull);

    // The server comes back; the complaint goes away by itself, no button. The
    // pass straight after the failure fetches nobody (both feeds were just
    // asked), so the cure needs the stale stamp, as every other pass here does.
    final healed = await feeds.refreshPass();
    expect(healed, isEmpty);
    expect(feeds.problems.single.label, 'A');
    aIsBroken = false;
    tom.markFeedChecked(
      id: tom.listFeeds().firstWhere((f) => f.label == 'A').id,
      at: DateTime.now().toUtc().subtract(const Duration(hours: 2)),
    );
    await feeds.refreshPass();
    expect(feeds.problems, isEmpty);
    expect(tom.upcomingEvents(withinDays: 14).map((e) => e.summary), [
      'A new',
      'B new',
    ]);
    feeds.dispose();
  });

  testWidgets('the home screen names the feed that did not refresh',
      (tester) async {
    final tom = Tom.openInMemory();
    final start = todayUtc().add(const Duration(days: 3));
    tom.syncFeed(
      label: 'Work',
      kind: FeedSourceKind.url,
      source: 'https://x/work.ics',
      icsText: ics('Kickoff', start),
    );
    var broken = true;
    final feeds = FeedRefresher(
      tom: tom,
      fetcher: FeedFetcher(
        client: MockClient((req) async => broken
            ? http.Response('nope', 503)
            : http.Response(ics('Kickoff', start), 200)),
      ),
    );

    // A pass with nobody watching, which is precisely when there is no snack bar
    // to tell anyone anything.
    await feeds.refreshPass();
    expect(broken, isTrue);

    await tester.pumpWidget(MaterialApp(home: TomHome(tom: tom, feeds: feeds)));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('feed-problem')), findsOneWidget);
    expect(find.textContaining('Work did not refresh'), findsOneWidget);
    expect(find.textContaining('HTTP 503'), findsOneWidget);

    // Tapping it goes to the one screen where a feed can be fetched by hand.
    await tester.tap(find.byKey(const Key('feed-problem')));
    await tester.pumpAndSettle();
    expect(find.text('Calendar feeds'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();

    // Fixed on the server's side, and the notice goes with the next pass.
    broken = false;
    tom.markFeedChecked(
      id: tom.listFeeds().single.id,
      at: DateTime.now().toUtc().subtract(const Duration(hours: 2)),
    );
    await feeds.refreshPass();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('feed-problem')), findsNothing);
    // `TomHome` owns the schedule it is handed, as it owns the database handle,
    // so this test does not dispose either.
  });

  testWidgets('a resume behind a feed nobody has asked yet fetches it',
      (tester) async {
    final tom = Tom.openInMemory();
    final start = todayUtc().add(const Duration(days: 3));
    tom.syncFeed(
      label: 'Work',
      kind: FeedSourceKind.url,
      source: 'https://x/work.ics',
      icsText: ics('Kickoff', start),
    );
    var asks = 0;
    final feeds = FeedRefresher(
      tom: tom,
      fetcher: FeedFetcher(
        client: MockClient((req) async {
          asks++;
          return http.Response(ics('Kickoff', start), 200);
        }),
      ),
    );

    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    // The app woke from an hour asleep: no timer fired while it was suspended, so
    // the interval cannot see this and the resume handler has to.
    feeds.didChangeAppLifecycleState(AppLifecycleState.inactive);
    expect(asks, 0);
    feeds.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(asks, 1);
    // Resumed again a moment later asks nothing: staleness is still the question.
    feeds.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(asks, 1);
    feeds.dispose();
  });

  testWidgets('a switched-off schedule asks nobody, whenever it is asked to',
      (tester) async {
    final tom = Tom.openInMemory();
    final start = todayUtc().add(const Duration(days: 3));
    tom.syncFeed(
      label: 'Work',
      kind: FeedSourceKind.url,
      source: 'https://x/work.ics',
      icsText: ics('Kickoff', start),
    );
    var asks = 0;
    final feeds = FeedRefresher(
      tom: tom,
      // The chosen "never", read out of a database as `main` would read it.
      policy: FeedRefreshPolicy.stored(null),
      fetcher: FeedFetcher(
        client: MockClient((req) async {
          asks++;
          return http.Response(ics('Kickoff', start), 200);
        }),
      ),
    );

    feeds.start();
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    // Long past any startup delay, several intervals' worth of ticks, and a
    // wake-up on top of that — the three ways a scheduled app asks by itself.
    // The feed has never been asked, so only the choice can be stopping this.
    await tester.pump(const Duration(days: 1));
    await tester.pumpAndSettle();
    feeds.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(asks, 0);
    expect(feeds.lastPassAt, isNull, reason: 'no automatic pass ran at all');

    // Off is the schedule, not the ability to look: a button that stopped working
    // would make the choice un-sayable for anyone who wanted a feed now.
    final pressed = await feeds.refreshPass(force: true);
    expect(pressed.single.line, 'Work: 0 inserted, 1 updated');
    expect(asks, 1);
    feeds.dispose();
  });

  testWidgets('a changed interval takes effect while the app runs',
      (tester) async {
    final tom = Tom.openInMemory();
    final start = todayUtc().add(const Duration(days: 3));
    tom.syncFeed(
      label: 'Work',
      kind: FeedSourceKind.url,
      source: 'https://x/work.ics',
      icsText: ics('Kickoff', start),
    );
    var asks = 0;
    final feeds = FeedRefresher(
      tom: tom,
      policy: FeedRefreshPolicy.stored(null),
      fetcher: FeedFetcher(
        client: MockClient((req) async {
          asks++;
          return http.Response(ics('Kickoff', start), 200);
        }),
      ),
    );

    // Stamps the feed as asked two hours ago, which a half-minute schedule would
    // call stale — the way a pass is made to have something to do on request.
    void age() => tom.markFeedChecked(
      id: tom.listFeeds().single.id,
      at: DateTime.now().toUtc().subtract(const Duration(hours: 2)),
    );

    feeds.start();
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    expect(asks, 0);

    // The choice is made with the app already running, as it is on screen.
    age();
    feeds.setPolicy(
      const FeedRefreshPolicy(
        interval: Duration(seconds: 30),
        startupDelay: Duration.zero,
      ),
    );
    await tester.pumpAndSettle();
    expect(asks, 1, reason: 'the newly armed startup pass ran');

    // An interval that is running, not just a startup pass: age the stamp and one
    // tick's worth of time asks again.
    age();
    await tester.pump(const Duration(seconds: 30));
    await tester.pumpAndSettle();
    expect(asks, 2, reason: 'the interval itself is ticking');

    // Back off. Cancelling matters as much as arming: if the old timers kept
    // running, "never" would only take hold at the next launch.
    feeds.setPolicy(FeedRefreshPolicy.stored(null));
    age();
    await tester.pump(const Duration(minutes: 5));
    await tester.pumpAndSettle();
    expect(asks, 2);
    feeds.dispose();
  });
}
