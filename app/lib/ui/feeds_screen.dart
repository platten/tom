import 'package:flutter/material.dart';
import 'package:tom/feed_fetch.dart';
import 'package:tom/src/rust/api.dart';
import 'package:tom/src/rust/api/mirrors.dart';
import 'package:tom/ui/common.dart';

/// Calendar feeds: paste (or read) an ICS text, keep it under a label +
/// source identity, and see what landed. Re-syncing the same kind+source
/// updates events in place by UID — attendees whose email matches a person
/// link the event to them. URL feeds can also be fetched straight from their
/// source (conditionally, while the server keeps offering the same etag).
class FeedsScreen extends StatefulWidget {
  const FeedsScreen({super.key, required this.tom, this.fetcher});

  final Tom tom;

  /// Injectable for tests; the screen closes only the fetcher it created.
  final FeedFetcher? fetcher;

  @override
  State<FeedsScreen> createState() => _FeedsScreenState();
}

class _FeedsScreenState extends State<FeedsScreen> {
  static const _upcomingDays = 14;

  final _label = TextEditingController();
  final _source = TextEditingController();
  final _ics = TextEditingController();
  late final FeedFetcher _fetcher;
  late final bool _ownsFetcher;
  FeedSourceKind _kind = FeedSourceKind.url;

  List<CalendarFeed> _feeds = const [];
  List<CalendarEvent> _events = const [];
  Set<int> _refreshing = const {};

  @override
  void initState() {
    super.initState();
    _ownsFetcher = widget.fetcher == null;
    _fetcher = widget.fetcher ?? FeedFetcher();
    _load();
  }

  @override
  void dispose() {
    _label.dispose();
    _source.dispose();
    _ics.dispose();
    if (_ownsFetcher) _fetcher.close();
    super.dispose();
  }

  void _load() {
    setState(() {
      _feeds = widget.tom.listFeeds();
      _events = widget.tom.upcomingEvents(withinDays: _upcomingDays);
    });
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

  /// Fetches one feed over HTTP and syncs whatever came back; returns the
  /// line to report. Throws (via [FeedFetcher]) on a non-2xx status, which
  /// leaves the stored events untouched.
  Future<String> _fetchOne(CalendarFeed f) async {
    final result = await _fetcher.fetch(f.source, etag: f.etag);
    if (result.notModified) return '${f.label}: up to date';
    final outcome = widget.tom.syncFeed(
      label: f.label,
      kind: f.sourceKind,
      source: f.source,
      icsText: result.icsText!,
      etag: result.etag,
    );
    if (mounted) _load();
    final r = outcome.report;
    return '${f.label}: ${r.inserted} inserted, ${r.updated} updated';
  }

  Future<void> _refreshFeed(CalendarFeed f) async {
    if (_refreshing.contains(f.id)) return;
    setState(() => _refreshing = {..._refreshing, f.id});
    try {
      final line = await _fetchOne(f);
      if (mounted) _report(line);
    } on Object catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) {
        setState(() => _refreshing = {..._refreshing}..remove(f.id));
      }
    }
  }

  Future<void> _refreshAll() async {
    if (_refreshing.isNotEmpty) return;
    final targets = [
      for (final f in _feeds)
        if (f.sourceKind == FeedSourceKind.url) f,
    ];
    final lines = <String>[];
    try {
      // Sequentially, and reported as one line: a snack bar per feed would
      // queue behind the previous one for seconds on end.
      for (final f in targets) {
        setState(() => _refreshing = {f.id});
        lines.add(await _fetchOne(f));
      }
      if (mounted) _report(lines.join(' · '));
    } on Object catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _refreshing = const {});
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
              onPressed: _refreshing.isEmpty ? _refreshAll : null,
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            key: const Key('feed-label'),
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
                subtitle: Text(
                  '${_sourceLabel(f.sourceKind)} · ${f.source}'
                  '${f.lastSyncAt == null ? '' : ' · synced ${ymdHm(f.lastSyncAt!)}'}',
                ),
                // Only URL feeds can be fetched; file feeds keep pasting.
                trailing: f.sourceKind == FeedSourceKind.url
                    ? IconButton(
                        key: Key('refresh-${f.id}'),
                        icon: _refreshing.contains(f.id)
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.download),
                        tooltip: 'Fetch ${f.source}',
                        onPressed: () => _refreshFeed(f),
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
