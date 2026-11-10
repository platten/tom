import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:tom/feed_fetch.dart';
import 'package:tom/src/rust/api.dart';
import 'package:tom/src/rust/api/mirrors.dart';

/// When to ask a feed's source again. One interval governs the whole app, since
/// a 1:1 tracker's calendar data cannot meaningfully change faster than a
/// meeting can be booked; [startupDelay] exists so the first paint is not
/// competing with a network round trip.
///
/// A null [interval] is a choice the user made — "never on its own" — and not a
/// missing value: that is why this is a type of its own rather than a `Duration`
/// sitting on the refresher.
@immutable
class FeedRefreshPolicy {
  const FeedRefreshPolicy({
    this.interval = const Duration(hours: 1),
    this.startupDelay = const Duration(seconds: 4),
  });

  /// What a stored choice asks for: the minutes as Rust keeps them, or `null`
  /// for the row that means never. The unit lives here and not in Rust, so the
  /// options a screen offers are the only place a number and a duration are ever
  /// tied together — and the round trip back is [storedMinutes].
  ///
  /// Not `const`, since a value the user chose is not a literal.
  FeedRefreshPolicy.stored(int? minutes)
    : interval = minutes == null ? null : Duration(minutes: minutes),
      startupDelay = const Duration(seconds: 4);

  /// How often to check on its own, or null for never.
  final Duration? interval;
  final Duration startupDelay;

  /// The same choice in the shape the store keeps it in, so a schedule read at
  /// launch can be compared with one written by a dropdown.
  int? get storedMinutes => interval?.inMinutes;

  /// Whether anything will ever ask by itself.
  bool get scheduled => interval != null;

  bool isDue(CalendarFeed feed, DateTime now) => isFeedDue(
    lastCheckedAt: feed.lastCheckedAt,
    now: now,
    interval: interval,
  );

  /// The URL feeds that are due. Everything skipped is either fresh or a pasted
  /// file, which has no source to ask.
  List<CalendarFeed> dueAmong(List<CalendarFeed> feeds, DateTime now) => [
    for (final feed in feeds)
      if (isFetchable(feed) && isDue(feed, now)) feed,
  ];
}

/// Only URL feeds can be fetched; a pasted file feed has nothing to fetch from.
bool isFetchable(CalendarFeed feed) => feed.sourceKind == FeedSourceKind.url;

/// A feed is due when the app checks on a schedule at all, and when nothing has
/// ever asked its source or the last ask is [interval] old. Reading the *check*
/// stamp rather than the sync stamp is the whole point: a feed whose server
/// answers 304 for a month has a sync stamp from that month and would otherwise
/// be fetched on every pass forever, and one that answers 500 would be retried
/// on every pass too.
///
/// A null [interval] answers "not due" rather than throwing or fetching: the
/// chosen "never" then stops every automatic path through the one rule they all
/// already consult, instead of needing a second flag somewhere else to agree.
bool isFeedDue({
  required DateTime? lastCheckedAt,
  required DateTime now,
  required Duration? interval,
}) => interval != null &&
    (lastCheckedAt == null || now.difference(lastCheckedAt) >= interval);

/// One feed's fetch, reported however it ended. [error] is set when the attempt
/// did not work, so that a screen can show it in red while an unattended pass
/// just files it away.
@immutable
class FeedAttempt {
  const FeedAttempt(this.line, [this.error]);

  final String line;
  final Object? error;

  bool get failed => error != null;
}

/// Why a feed's last attempt did not work, as the home screen shows it. The
/// label travels with it because the home screen does not read the feed list
/// just to name one problem.
@immutable
class FeedProblem {
  const FeedProblem({required this.label, required this.message, this.feedId});

  final String label;
  final String message;

  /// Null for a pass that never got as far as any feed — the feed list itself
  /// could not be read.
  final int? feedId;

  @override
  String toString() => '$label: $message';
}

/// Fetches URL feeds: shortly after launch, once per interval, on resume, and
/// when a screen asks. A policy with no interval does only the last of those —
/// "never" stops the schedule, not the button.
///
/// It exists because nobody should have to press a button for the calendar to be
/// current, and because the automatic and the manual path have to agree about the
/// things that are easy to get wrong: stamping the attempt even when the answer
/// was 304 or a failure, never running two passes at once, carrying on past a
/// feed that is broken, and using the etag in the row as it is now rather than
/// the one read at the start.
///
/// [start] is what turns the schedule on, and only the application calls it — a
/// widget test that pushes a screen must not find itself making network requests
/// because a timer was started inside a fake-async zone.
class FeedRefresher extends ChangeNotifier with WidgetsBindingObserver {
  FeedRefresher({
    required this.tom,
    FeedFetcher? fetcher,
    FeedRefreshPolicy? policy,
  }) : _fetcher = fetcher ?? FeedFetcher(),
       _policy = policy ?? const FeedRefreshPolicy();

  final Tom tom;
  final FeedFetcher _fetcher;

  FeedRefreshPolicy _policy;

  /// The schedule in force. Read-only here on purpose: changing it has to re-arm
  /// the timers as well, which is [setPolicy]'s job.
  FeedRefreshPolicy get policy => _policy;

  Timer? _timer;
  Timer? _startup;
  bool _started = false;
  bool _running = false;
  bool _disposed = false;

  Set<int> _busy = const {};
  DateTime? _lastPassAt;
  FeedProblem? _passProblem;

  /// Feed id → why its last attempt did not work. In memory only, on purpose:
  /// a restart runs a pass within seconds of launch and finds out again by
  /// itself, whereas a stamp in the database would keep a long-since-fixed
  /// server looking broken across upgrades.
  final Map<int, FeedProblem> _problems = {};

  bool get running => _running;

  /// Whether this has been torn down, for a screen that has to decide whether to
  /// unregister itself and cannot know which side of `dispose()` its own
  /// teardown will run on.
  bool get disposed => _disposed;
  Set<int> get busyIds => _busy;
  DateTime? get lastPassAt => _lastPassAt;

  /// The complaints in the order they were first recorded — a feed that heals and
  /// breaks again moves to the end, which is right, since its complaint is
  /// newer. A pass that could not run at all leads the list: there would be
  /// nothing else on screen to explain it.
  List<FeedProblem> get problems => [?_passProblem, ..._problems.values];

  /// Starts the schedule. Idempotent, because a screen that was handed one must
  /// not add a second timer to it.
  void start() {
    if (_started) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    _arm();
  }

  /// Sets the timers, if there is a schedule to keep. Split out from [start]
  /// because [setPolicy] has to do this part again without doing the observer
  /// part a second time.
  void _arm() {
    final interval = _policy.interval;
    if (interval == null) return;
    // One pass soon after launch rather than at launch: the first frame should
    // not wait on a fetch, and a machine that woke from sleep counts as a launch
    // too. Then the interval takes over.
    _startup = Timer(_policy.startupDelay, () => unawaited(refreshPass()));
    _timer = Timer.periodic(interval, (_) => unawaited(refreshPass()));
  }

  /// Changes the schedule while the app runs, so that choosing "never" takes
  /// effect now rather than at the next launch.
  ///
  /// Cancelling first, always: re-arming on top of an old timer would leave the
  /// previous interval ticking forever, which is the same bug as a longer choice
  /// having no effect. The observer stays hooked — it does nothing while
  /// unscheduled, and unhooking it would make coming back depend on whether the
  /// app happened to be scheduled when it started.
  void setPolicy(FeedRefreshPolicy policy) {
    _policy = policy;
    _timer?.cancel();
    _timer = null;
    _startup?.cancel();
    _startup = null;
    if (_started) _arm();
    // Even unscheduled: a screen shows whether there is a schedule, and its
    // listeners should hear about the choice either way.
    _notify();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Coming back from an hour asleep is the case the interval cannot see, since
    // no timer fires while the app is suspended. Whether anything is actually
    // stale is `isFeedDue`'s question, so resuming twice a minute fetches nothing.
    // A chosen "never" is not a schedule waking up, so it does not fetch either.
    if (state == AppLifecycleState.resumed && _policy.scheduled) {
      unawaited(refreshPass());
    }
  }

  /// Fetches every due (or, with [force], every) URL feed, one after another,
  /// and returns one [FeedAttempt] per feed.
  ///
  /// Sequentially, and reported per feed rather than as one snack bar each: the
  /// messenger would queue them behind one another for seconds. A feed that fails
  /// does not stop the ones after it — one dead URL out of four is no reason to
  /// leave the other three stale. That is a change from the button's old
  /// behaviour, which threw on the first failure and never reached the rest.
  Future<List<FeedAttempt>> refreshPass({bool force = false}) async {
    if (_running) return const [];
    _running = true;
    _notify();
    final attempts = <FeedAttempt>[];
    try {
      final feeds = tom.listFeeds();
      // A feed deleted while we were idle cannot be refreshed, and its old
      // complaint must not sit on screen pointing at nothing.
      final known = {for (final f in feeds) f.id};
      _problems.removeWhere((id, _) => !known.contains(id));
      // The due set is computed once, from the list just read: a sync can move a
      // stamp, and recomputing per feed would let one pass chase itself around
      // feeds that only became due because of this pass.
      final targets = force
          ? feeds.where(isFetchable)
          : policy.dueAmong(feeds, DateTime.now().toUtc());
      for (final feed in targets) {
        attempts.add(await _attempt(feed));
      }
      _passProblem = null;
      _lastPassAt = DateTime.now().toUtc();
    } on Object catch (e) {
      // The pass itself, not one feed: the feed list could not be read. Not
      // swallowable, since every feed's freshness would silently stop changing.
      _passProblem = FeedProblem(label: 'Feeds', message: '$e');
    } finally {
      _running = false;
      _busy = const {};
      _notify();
    }
    return attempts;
  }

  /// Fetches one feed however long ago it was last asked — a button press.
  Future<FeedAttempt> refreshOne(CalendarFeed feed) async {
    if (_busy.contains(feed.id)) {
      return FeedAttempt('${feed.label}: already fetching that one');
    }
    return _attempt(feed);
  }

  /// Fetches [listed], syncs what came back and stamps the attempt. Never
  /// throws: the caller asked for a line to show, and an unattended pass has no
  /// context in which a throw would mean anything.
  Future<FeedAttempt> _attempt(CalendarFeed listed) async {
    _setBusy(listed.id, true);
    Object? failure;
    String line;
    try {
      // Re-read by id: syncing another feed can change what `list_feeds` reports
      // and a restore can take this row away while we fetch, while the etag to
      // send has to come from the row as it is now.
      final feed = tom.getFeed(id: listed.id);
      final result = await _fetcher.fetch(feed.source, etag: feed.etag);
      if (result.notModified) {
        line = '${feed.label}: up to date';
      } else {
        final report = tom
            .syncFeed(
              label: feed.label,
              kind: feed.sourceKind,
              source: feed.source,
              icsText: result.icsText!,
              etag: result.etag,
            )
            .report;
        line =
            '${feed.label}: ${report.inserted} inserted, ${report.updated} updated';
      }
    } on Object catch (e) {
      failure = e;
      line = '${listed.label}: $e';
    }
    // Whatever the answer was, we asked — and *asking* is what the next pass
    // reads. A 304 syncs nothing and a 500 syncs nothing, so without this stamp
    // both would be fetched again on the next tick, and the next, forever.
    try {
      tom.markFeedChecked(id: listed.id, at: DateTime.now().toUtc());
    } on Object catch (e) {
      // Then the row is gone — a restore ran while we were fetching — and what
      // the server said is moot: the line has to say what is actually true.
      failure = e;
      line = '${listed.label}: could not record the attempt ($e)';
    }
    if (failure == null) {
      _problems.remove(listed.id);
    } else {
      _problems[listed.id] = FeedProblem(
        label: listed.label,
        message: '$failure',
        feedId: listed.id,
      );
    }
    _setBusy(listed.id, false);
    return FeedAttempt(line, failure);
  }

  void _setBusy(int id, bool busy) {
    final next = {..._busy};
    if (busy) {
      next.add(id);
    } else {
      next.remove(id);
    }
    _busy = next;
    _notify();
  }

  @override
  void removeListener(VoidCallback listener) {
    // Tolerated after dispose. Which side of `dispose()` a screen's teardown runs
    // on depends on who created this — the app or the screen — and asserting here
    // would make every caller responsible for knowing that order.
    if (_disposed) return;
    super.removeListener(listener);
  }

  /// An attempt still in flight when the app is torn down finishes afterwards,
  /// and by then there is nobody left to tell — `ChangeNotifier` makes that a
  /// debug assertion rather than a no-op, so it has to be declined here.
  void _notify() {
    if (_disposed) return;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _startup?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    // Always, whoever injected the fetcher: closing exactly once needs one rule,
    // and this object is the only thing that outlives a single screen's use of
    // it. `FeedFetcher.close` on a `MockClient` is a no-op, so tests are unaffected.
    _fetcher.close();
    super.dispose();
  }
}
