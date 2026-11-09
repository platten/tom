import 'package:flutter/material.dart';
import 'package:tom/src/rust/api.dart';
import 'package:tom/src/rust/api/mirrors.dart';
import 'package:tom/ui/common.dart';

/// Calendar feeds: paste (or read) an ICS text, keep it under a label +
/// source identity, and see what landed. Re-syncing the same kind+source
/// updates events in place by UID — attendees whose email matches a person
/// link the event to them.
class FeedsScreen extends StatefulWidget {
  const FeedsScreen({super.key, required this.tom});

  final Tom tom;

  @override
  State<FeedsScreen> createState() => _FeedsScreenState();
}

class _FeedsScreenState extends State<FeedsScreen> {
  static const _upcomingDays = 14;

  final _label = TextEditingController();
  final _source = TextEditingController();
  final _ics = TextEditingController();
  FeedSourceKind _kind = FeedSourceKind.url;

  List<CalendarFeed> _feeds = const [];
  List<CalendarEvent> _events = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _label.dispose();
    _source.dispose();
    _ics.dispose();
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

  String _sourceLabel(FeedSourceKind k) =>
      k == FeedSourceKind.url ? 'URL' : 'file';

  @override
  Widget build(BuildContext context) {
    final feedLabels = {for (final f in _feeds) f.id: f.label};
    return Scaffold(
      appBar: AppBar(title: const Text('Calendar feeds')),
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
                leading: const Icon(Icons.event),
                title: Text(f.label),
                subtitle: Text(
                  '${_sourceLabel(f.sourceKind)} · ${f.source}'
                  '${f.lastSyncAt == null ? '' : ' · synced ${ymdHm(f.lastSyncAt!)}'}',
                ),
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
