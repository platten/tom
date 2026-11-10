import 'package:flutter/material.dart';
import 'package:tom/commands.dart';
import 'package:tom/feed_refresh.dart';
import 'package:tom/src/rust/api.dart';
import 'package:tom/src/rust/api/mirrors.dart';
import 'package:tom/ui/common.dart';

/// Calendar feeds: paste (or read) an ICS text, keep it under a label +
/// source identity, and see what landed. Re-syncing the same kind+source
/// updates events in place by UID — attendees whose email matches a person
/// link the event to them. URL feeds are also fetched from their source on the
/// app's own schedule (conditionally, while the server keeps offering the same
/// etag); the buttons here are the manual version of the same attempt, and they
/// still work when that schedule is switched off here.
class FeedsScreen extends StatefulWidget {
  const FeedsScreen({super.key, required this.tom, this.feeds});

  final Tom tom;

  /// The app's schedule, so that these buttons, the spinners and the stamps all
  /// describe the passes the app is really running. Injectable for tests — and
  /// optional: with none, the screen builds its own *unstarted* refresher, which
  /// fetches only when pressed and is closed on dispose.
  final FeedRefresher? feeds;

  @override
  State<FeedsScreen> createState() => _FeedsScreenState();
}

class _FeedsScreenState extends State<FeedsScreen> {
  static const _upcomingDays = 14;

  final _label = TextEditingController();
  final _source = TextEditingController();
  final _ics = TextEditingController();
  late final FeedRefresher _refresh;
  late final bool _ownsRefresher;
  FeedSourceKind _kind = FeedSourceKind.url;

  List<CalendarFeed> _feeds = const [];
  List<CalendarEvent> _events = const [];

  /// How often the app checks URL feeds by itself, in minutes, or null for the
  /// choice "never". Read from the store on every load rather than kept only in
  /// this screen's memory, so that a second screen — or the next launch — cannot
  /// show a different answer than the one the schedule is running on.
  int? _minutes;

  /// The choices on offer. A handful rather than a number field, because each one
  /// is a different assumption about how fast a meeting can get booked, and a
  /// typed "7" would be an assumption nobody meant to make. The bounds the store
  /// enforces are wider than this list on purpose: what a person may pick and what
  /// the app is able to keep are two different questions.
  static const _intervals = <(int?, String)>[
    (null, 'Never'),
    (15, 'Every 15 minutes'),
    (60, 'Every hour'),
    (360, 'Every 6 hours'),
    (1440, 'Every day'),
  ];

  /// Owned rather than borrowed from the label field — see the same note in
  /// `SearchScreen`.
  final _labelFocus = FocusNode(debugLabel: 'feed label');

  /// The two commands this screen can answer better than home can: it is already
  /// the feeds screen, and it can see which feeds there are to fetch. Released on
  /// pop, which is what hands them back to home.
  TomClaim? _claims;

  @override
  void initState() {
    super.initState();
    _ownsRefresher = widget.feeds == null;
    _refresh = widget.feeds ?? FeedRefresher(tom: widget.tom);
    _claims = TomCommandLayer.maybeOf(context)?.claim({
      TomCommand.calendarFeeds: _answerCalendarFeeds,
      TomCommand.refreshFeeds: _refreshFromCommand,
    });
    // Every attempt the app makes re-reads this screen: an automatic pass changes
    // the very rows and stamps shown here, and there is no other way for the
    // stamps to arrive while the user is looking at them.
    _refresh.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    // First, so nothing is left holding a handler bound to a disposed state.
    _claims?.release();
    _labelFocus.dispose();
    _label.dispose();
    _source.dispose();
    _ics.dispose();
    _refresh.removeListener(_load);
    // An injected refresher outlives this screen; an owned one owns the HTTP
    // client too, so it is closed here and only here.
    if (_ownsRefresher) _refresh.dispose();
    super.dispose();
  }

  /// ⌘⇧F with this screen already open: the caret goes on to the label of the
  /// next feed, which is the same intention one menu item further on. Home's
  /// handler would push a second copy of this screen instead.
  Future<void> _answerCalendarFeeds() async => _labelFocus.requestFocus();

  /// ⌘R with this screen open, where the spinners and stamps are on hand to show
  /// the answer.
  ///
  /// The toolbar button does none of this reporting because it is only drawn when
  /// a URL feed exists, and only enabled when no pass is running — so it can
  /// assume both. A key cannot assume them, and a key that silently does nothing
  /// reads as a broken key.
  Future<void> _refreshFromCommand() async {
    if (_refresh.running) {
      _report('Already fetching — the spinners say which');
      return;
    }
    if (!_feeds.any(isFetchable)) {
      _report('No URL feed is stored, so there is nothing to fetch');
      return;
    }
    await _refreshAll();
  }

  void _load() {
    if (!mounted) return;
    final minutes = widget.tom.feedRefreshMinutes();
    setState(() {
      _feeds = widget.tom.listFeeds();
      _events = widget.tom.upcomingEvents(withinDays: _upcomingDays);
      _minutes = minutes;
    });
  }

  /// Writes the choice, and only then shows it. The order is the point: a
  /// dropdown that moved to something the store refused would be a promise this
  /// app does not keep, and the next launch would quietly put it back.
  void _chooseMinutes(int? minutes) {
    try {
      widget.tom.setFeedRefreshMinutes(minutes: minutes);
    } on Object catch (e) {
      showError(context, e);
      return;
    }
    setState(() => _minutes = minutes);
    // The schedule running right now changes with it, so that choosing "never"
    // stops tonight's ticks and choosing an hour does not wait for a relaunch.
    _refresh.setPolicy(FeedRefreshPolicy.stored(minutes));
  }

  /// The offered choices, plus whatever number the store is holding that is not
  /// one of them: a dropdown whose current value is missing from its items asserts
  /// rather than showing it, and the store keeps a number a hand-edited file put
  /// there instead of throwing it away.
  List<DropdownMenuItem<int?>> get _intervalItems {
    final items = [
      for (final (minutes, label) in _intervals)
        DropdownMenuItem<int?>(value: minutes, child: Text(label)),
    ];
    if (!_intervals.any((choice) => choice.$1 == _minutes)) {
      items.insert(
        0,
        DropdownMenuItem<int?>(
          value: _minutes,
          child: Text('Every $_minutes minutes'),
        ),
      );
    }
    return items;
  }

  void _sync() {
    final label = _label.text.trim();
    final source = _source.text.trim();
    final ics = _ics.text;
    if (label.isEmpty || source.isEmpty || ics.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Label, source and ICS text are all needed')),
      );
      return;
    }
    try {
      final outcome = widget.tom.syncFeed(
        label: label,
        kind: _kind,
        source: source,
        icsText: ics,
      );
      _ics.clear();
      _load();
      final r = outcome.report;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('$label: ${r.inserted} inserted, ${r.updated} updated')),
      );
    } on Object catch (e) {
      showError(context, e);
    }
  }

  void _report(String line) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(line)));
  }

  /// One feed, now — the same attempt the schedule makes, just forced past the
  /// freshness rule. The attempt never throws, so the line carries the failure
  /// either way; only the colour depends on how it ended.
  Future<void> _refreshFeed(CalendarFeed f) async {
    final attempt = await _refresh.refreshOne(f);
    if (!mounted) return;
    if (attempt.failed) {
      showProblem(context, attempt.line);
    } else {
      _report(attempt.line);
    }
  }

  Future<void> _refreshAll() async {
    // One bar for the whole pass: a snack bar per feed would queue behind the
    // previous one for seconds on end. Failures go out in the red bar alone,
    // naming each feed that failed — and the feeds that did work are not worth
    // a second bar when nothing about them changed.
    final attempts = await _refresh.refreshPass(force: true);
    if (!mounted || attempts.isEmpty) return;
    final failed = attempts.where((a) => a.failed).toList();
    if (failed.isEmpty) {
      _report(attempts.map((a) => a.line).join(' · '));
    } else {
      showProblem(context, failed.map((a) => a.line).join(' · '));
    }
  }

  String _sourceLabel(FeedSourceKind k) =>
      k == FeedSourceKind.url ? 'URL' : 'file';

  @override
  Widget build(BuildContext context) {
    final feedLabels = {for (final f in _feeds) f.id: f.label};
    return Scaffold(
      appBar: AppBar(
        title: const Text('Calendar feeds'),
        actions: [
          if (_feeds.any((f) => f.sourceKind == FeedSourceKind.url))
            IconButton(
              key: const Key('refresh-all'),
              icon: const Icon(Icons.sync),
              tooltip: 'Fetch all URL feeds',
              // Disabled while any pass is running, automatic or not: two passes
              // at once would fetch the same feed twice and race on its etag.
              onPressed: _refresh.running ? null : _refreshAll,
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            key: const Key('feed-label'),
            focusNode: _labelFocus,
            controller: _label,
            decoration: const InputDecoration(
              labelText: 'Label',
              hintText: 'e.g. Work calendar',
            ),
          ),
          DropdownButtonFormField<FeedSourceKind>(
            key: const Key('feed-kind'),
            initialValue: _kind,
            items: const [
              DropdownMenuItem(
                value: FeedSourceKind.url,
                child: Text('URL'),
              ),
              DropdownMenuItem(
                value: FeedSourceKind.file,
                child: Text('File'),
              ),
            ],
            onChanged: (v) => setState(() => _kind = v ?? _kind),
          ),
          TextField(
            key: const Key('feed-source'),
            controller: _source,
            decoration: const InputDecoration(
              labelText: 'Source',
              hintText: 'Feed URL or .ics path — the identity it is filed under',
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'ICS contents',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          TextField(
            key: const Key('feed-ics'),
            controller: _ics,
            maxLines: null,
            minLines: 6,
            decoration: const InputDecoration(
              border: OutlineInputBorder(),
              hintText: 'Paste the .ics text here',
            ),
          ),
          const SizedBox(height: 24),
          FilledButton.icon(
            key: const Key('sync'),
            icon: const Icon(Icons.sync),
            label: const Text('Sync feed'),
            onPressed: _sync,
          ),
          const SizedBox(height: 24),
          // The app's own schedule, above the feeds it applies to. One interval
          // for all of them, because a feed that is checked more often than the
          // others is not a thing a 1:1 calendar needs, and because a per-feed
          // choice would be five settings to find.
          DropdownButtonFormField<int?>(
            key: const Key('feed-interval'),
            initialValue: _minutes,
            decoration: const InputDecoration(
              labelText: 'Check URL feeds',
              helperText: 'How often TOM fetches on its own',
            ),
            items: _intervalItems,
            onChanged: _chooseMinutes,
          ),
          const SizedBox(height: 24),
          Text('Feeds', style: Theme.of(context).textTheme.titleLarge),
          if (_feeds.isEmpty)
            const Padding(
              padding: EdgeInsets.all(12),
              child: Text('Nothing synced yet.'),
            ),
          for (final f in _feeds)
            Card(
              child: ListTile(
                key: Key('feed-${f.id}'),
                leading: const Icon(Icons.event),
                title: Text(f.label),
                // Both stamps, because they answer different questions: "changed
                // then" and "looked then". A feed whose server keeps answering 304
                // has an old sync stamp and a fresh check stamp, and without the
                // second one there is no way to tell that from a dead source.
                subtitle: Text(
                  '${_sourceLabel(f.sourceKind)} · ${f.source}'
                  '${f.lastSyncAt == null ? '' : ' · synced ${ymdHm(f.lastSyncAt!)}'}'
                  '${f.lastCheckedAt == null ? '' : ' · checked ${ymdHm(f.lastCheckedAt!)}'}',
                ),
                // Only URL feeds can be fetched; file feeds keep pasting.
                trailing: f.sourceKind == FeedSourceKind.url
                    ? IconButton(
                        key: Key('refresh-${f.id}'),
                        // The spinner is the schedule's state, not this screen's:
                        // an automatic pass shows up here as it runs.
                        icon: _refresh.busyIds.contains(f.id)
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.download),
                        tooltip: 'Fetch ${f.source}',
                        onPressed: _refresh.busyIds.contains(f.id)
                            ? null
                            : () => _refreshFeed(f),
                      )
                    : null,
              ),
            ),
          const SizedBox(height: 24),
          Text(
            'Next $_upcomingDays days',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          if (_events.isEmpty)
            const Padding(
              padding: EdgeInsets.all(12),
              child: Text('Nothing on the calendar soon.'),
            ),
          for (final e in _events)
            Card(
              child: ListTile(
                leading: const Icon(Icons.schedule),
                title: Text(e.summary),
                subtitle: Text(
                  '${ymdHm(e.startAt)}'
                  '${e.endAt == null ? '' : ' – ${ymdHm(e.endAt!)}'}'
                  ' · ${feedLabels[e.feedId] ?? 'feed ${e.feedId}'}',
                ),
              ),
            ),
        ],
      ),
    );
  }
}
