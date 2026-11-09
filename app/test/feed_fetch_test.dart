// URL-feed fetching, driven through MockClient so the tests never touch the
// network. The fetcher is injected through a *never started* FeedRefresher —
// which is now the only path these buttons use — and the sync side is the same
// bridge path the paste flow uses.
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
import 'package:tom/ui/feeds_screen.dart';

String stamp(DateTime d) {
  final u = d.toUtc();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${u.year}${two(u.month)}${two(u.day)}'
      'T${two(u.hour)}${two(u.minute)}${two(u.second)}Z';
}

String ics(String summary, DateTime start, {String uid = 'e1@fetch'}) => [
      'BEGIN:VCALENDAR',
      'BEGIN:VEVENT',
      'UID:$uid',
      'SUMMARY:$summary',
      'DTSTART:${stamp(start)}',
      'END:VEVENT',
      'END:VCALENDAR',
    ].join('\r\n');

void main() {
  setUpAll(() async {
    final dylib = File(
      '${Directory.current.path}/../target/debug/libtom_bridge.dylib',
    ).absolute;
    await RustLib.init(externalLibrary: ExternalLibrary.open(dylib.path));
  });

  // Snack bars queue: clear the previous one before expecting the next.
  void clearSnackBar(WidgetTester tester) {
    tester
        .state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger))
        .clearSnackBars();
  }

  Future<void> tapRefresh(WidgetTester tester, Finder target) async {
    await tester.dragUntilVisible(
      target,
      find.byType(ListView),
      const Offset(0, -120),
    );
    // dragUntilVisible stops the moment the row is visible — at the very
    // scroll edge, where taps miss. Pull it properly into view first.
    await tester.drag(find.byType(ListView), const Offset(0, -60));
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets('a URL feed fetches, then re-fetches conditionally',
      (tester) async {
    final tom = Tom.openInMemory();
    final start = todayUtc().add(const Duration(days: 3));
    final outcome = tom.syncFeed(
      label: 'Work',
      kind: FeedSourceKind.url,
      source: 'https://x/feed.ics',
      icsText: ics('Kickoff', start),
    );

    final sentTokens = <String?>[];
    var notModified = false;
    final fetcher = FeedFetcher(
      client: MockClient((req) async {
        expect(req.url.toString(), 'https://x/feed.ics');
        sentTokens.add(req.headers['If-None-Match']);
        if (notModified) return http.Response('', 304);
        return http.Response(
          ics('1:1 Alice', start.add(const Duration(days: 1))),
          200,
          headers: {'etag': '"v2"'},
        );
      }),
    );

    final feeds = FeedRefresher(tom: tom, fetcher: fetcher);
    addTearDown(feeds.dispose);

    await tester.pumpWidget(
      MaterialApp(home: FeedsScreen(tom: tom, feeds: feeds)),
    );
    await tester.pumpAndSettle();

    final refresh = find.byKey(Key('refresh-${outcome.feedId}'));
    await tapRefresh(tester, refresh);

    // A pasted feed has no stored etag, so the first fetch is unconditional;
    // the same UID updates in place, and the new etag goes back through the
    // bridge for next time.
    expect(sentTokens, [null]);
    expect(find.textContaining('Work: 0 inserted, 1 updated'), findsOneWidget);
    expect(tom.upcomingEvents(withinDays: 14).single.summary, '1:1 Alice');
    expect(tom.listFeeds().single.etag, '"v2"');

    notModified = true;
    clearSnackBar(tester);
    await tester.pumpAndSettle();
    await tapRefresh(tester, refresh);

    expect(sentTokens.last, '"v2"');
    expect(find.text('Work: up to date'), findsOneWidget);
  });

  testWidgets('refresh-all fetches every URL feed and reports one line',
      (tester) async {
    final tom = Tom.openInMemory();
    final start = todayUtc().add(const Duration(days: 3));
    tom.syncFeed(
      label: 'A',
      kind: FeedSourceKind.url,
      source: 'https://x/a.ics',
      icsText: ics('A old', start, uid: 'a@fetch'),
    );
    tom.syncFeed(
      label: 'B',
      kind: FeedSourceKind.url,
      source: 'https://x/b.ics',
      icsText: ics('B old', start, uid: 'b@fetch'),
      etag: '"b1"',
    );
    final fetcher = FeedFetcher(
      client: MockClient((req) async {
        if (req.url.path.endsWith('/b.ics')) {
          expect(req.headers['If-None-Match'], '"b1"');
          return http.Response('', 304);
        }
        return http.Response(
          ics('A new', start, uid: 'a@fetch'),
          200,
          headers: {'etag': '"a2"'},
        );
      }),
    );

    final feeds = FeedRefresher(tom: tom, fetcher: fetcher);
    addTearDown(feeds.dispose);

    await tester.pumpWidget(
      MaterialApp(home: FeedsScreen(tom: tom, feeds: feeds)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('refresh-all')));
    await tester.pumpAndSettle();

    expect(
      find.text('A: 0 inserted, 1 updated · B: up to date'),
      findsOneWidget,
    );
    expect(tom.listFeeds().map((f) => f.etag).toList(), ['"a2"', '"b1"']);
  });

  testWidgets(
      'a failed fetch reports the status, records the attempt and keeps stored '
      'events', (tester) async {
    final tom = Tom.openInMemory();
    final start = todayUtc().add(const Duration(days: 3));
    final outcome = tom.syncFeed(
      label: 'Work',
      kind: FeedSourceKind.url,
      source: 'https://x/feed.ics',
      icsText: ics('Kickoff', start),
    );
    final fetcher = FeedFetcher(
      client: MockClient((req) async => http.Response('nope', 500)),
    );

    final feeds = FeedRefresher(tom: tom, fetcher: fetcher);
    addTearDown(feeds.dispose);

    await tester.pumpWidget(
      MaterialApp(home: FeedsScreen(tom: tom, feeds: feeds)),
    );
    await tester.pumpAndSettle();

    final refresh = find.byKey(Key('refresh-${outcome.feedId}'));
    await tapRefresh(tester, refresh);

    expect(
      find.textContaining('responded with HTTP 500'),
      findsOneWidget,
    );
    expect(tom.upcomingEvents(withinDays: 14).single.summary, 'Kickoff');
    expect(tom.listFeeds().single.etag, isNull);
    // The attempt is recorded even though it learned nothing, which is the only
    // reason an unreachable URL is asked once an hour rather than once a tick.
    expect(tom.listFeeds().single.lastCheckedAt, isNotNull);
  });
}
