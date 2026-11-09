import 'package:flutter/material.dart';
import 'package:tom/feed_refresh.dart';
import 'package:tom/src/rust/api.dart';
import 'package:tom/src/rust/api/mirrors.dart';
import 'package:tom/ui/common.dart';
import 'package:tom/ui/export_backup.dart';
import 'package:tom/ui/feeds_screen.dart';
import 'package:tom/ui/person_form.dart';
import 'package:tom/ui/person_screen.dart';
import 'package:tom/ui/restore_backup.dart';
import 'package:tom/ui/search_screen.dart';

class TomHome extends StatefulWidget {
  const TomHome({super.key, required this.tom, this.feeds});

  final Tom tom;

  /// The app's feed schedule, created in `main` and disposed here — exactly as
  /// the database handle opened in `main` is disposed here. Nullable so that a
  /// screen-only test needs no schedule at all: an unstarted refresher never
  /// fetches, which is what keeps widget tests off the network.
  final FeedRefresher? feeds;

  @override
  State<TomHome> createState() => _TomHomeState();
}

class _TomHomeState extends State<TomHome> {
  List<DueEntry> _due = const [];
  List<Person> _people = const [];
  List<Person> _archived = const [];
  Map<int, int> _openCounts = const {};
  Map<int, CalendarEvent> _nextEvents = const {};
  bool _showArchived = false;

  @override
  void initState() {
    super.initState();
    widget.feeds?.addListener(_feedsSettled);
    _refresh();
  }

  @override
  void dispose() {
    widget.feeds?.removeListener(_feedsSettled);
    widget.feeds?.dispose();
    widget.tom.dispose();
    super.dispose();
  }

  /// A pass writes events, and events decide who on this screen counts as
  /// already scheduled — so the queue is re-read after one. Only once it is
  /// over: the per-feed spinner toggles notify as well, and re-reading the whole
  /// queue on each of those would change nothing on screen.
  void _feedsSettled() {
    if (widget.feeds?.running ?? false) return;
    if (mounted) setState(_refresh);
  }

  void _refresh() {
    final today = todayUtc();
    final due = widget.tom.dueReport(today: today);
    // A due person whose calendar feed already has their next 1:1 booked is a
    // different conversation than one who is simply overdue.
    final nextEvents = <int, CalendarEvent>{};
    for (final entry in due) {
      final event = widget.tom.nextEventForPerson(personId: entry.personId);
      if (event != null) nextEvents[entry.personId] = event;
    }
    // Archived people load too — the queue excludes them (cadence-wise the
    // service already does), but they need a visible route back.
    final all = widget.tom.listPeople(includeArchived: true);
    setState(() {
      _due = due;
      _nextEvents = nextEvents;
      _people = [
        for (final p in all)
          if (!p.isArchived) p,
      ];
      _archived = [
        for (final p in all)
          if (p.isArchived) p,
      ];
      _openCounts = {
        for (final p in all) p.id: widget.tom.openItemCount(personId: p.id),
      };
    });
  }

  Future<void> _openPerson(int id) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PersonScreen(tom: widget.tom, personId: id),
      ),
    );
    if (mounted) _refresh();
  }

  Future<void> _openFeeds() async {
    await Navigator.of(context).push(
      // The same schedule, not a second one: the screen reports on the passes
      // the app is already running, and shows its spinners from their state.
      MaterialPageRoute(
        builder: (_) => FeedsScreen(tom: widget.tom, feeds: widget.feeds),
      ),
    );
    // A feed synced while we were away changes who counts as scheduled.
    if (mounted) _refresh();
  }

  Future<void> _addPerson() async {
    final draft = await PersonFormDialog.show(context);
    if (draft == null || !mounted) return;
    try {
      final created = widget.tom.createPerson(draft: draft);
      _refresh();
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Added ${created.name}')));
    } on Object catch (e) {
      showError(context, e);
    }
  }

  void _restore(Person p) {
    try {
      widget.tom.setPersonArchived(id: p.id, archived: false);
      _refresh();
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Restored ${p.name}')));
    } on Object catch (e) {
      showError(context, e);
    }
  }

  Future<void> _export() async {
    try {
      final outcome = await exportDatabaseJson(widget.tom);
      if (!mounted) return;
      final path = outcome.path;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            path == null ? 'Export cancelled' : 'Exported to $path',
          ),
        ),
      );
    } on Object catch (e) {
      showError(context, e);
    }
  }

  /// A restore replaces the whole database, so the queue, the people and the
  /// counts on screen are all stale afterwards — hence the refresh.
  Future<void> _restoreFromBackup() async {
    try {
      final outcome = await restoreDatabaseJson(context, widget.tom);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(switch (outcome.status) {
            RestoreStatus.restored =>
              'Restored ${countsSummary(outcome.counts!)}',
            RestoreStatus.cancelled => 'Restore cancelled',
            RestoreStatus.noPanel =>
              'There is no file panel here to pick a backup with',
          }),
        ),
      );
      if (outcome.status == RestoreStatus.restored) _refresh();
    } on Object catch (e) {
      showError(context, e);
    }
  }

  /// A feed that could not be fetched is not an error to dismiss: the queue on
  /// screen was built from whatever events are already stored, and the whole
  /// point of automatic refresh is that nobody pressed anything to learn
  /// otherwise. So it stays up, quietly, until a later attempt succeeds — and
  /// tapping it goes to the one screen where a feed can be fetched by hand.
  Widget? _feedProblems() {
    final problems = widget.feeds?.problems ?? const <FeedProblem>[];
    if (problems.isEmpty) return null;
    final headline = problems.length == 1
        ? '${problems.single.label} did not refresh: ${problems.single.message}'
        : '${problems.length} feeds did not refresh · '
            '${problems.map((p) => p.label).join(', ')}';
    return Card(
      // Not `feed-<id>`: those keys belong to the feed rows on the other screen.
      key: const Key('feed-problem'),
      color: Colors.red.shade50,
      child: ListTile(
        leading: const Icon(Icons.error_outline),
        title: Text(headline),
        subtitle: problems.length == 1
            ? const Text(
                'The events behind this list are the last ones fetched. '
                'Tap to try again.',
              )
            : Text(
                problems.map((p) => '${p.label}: ${p.message}').join('\n'),
              ),
        onTap: _openFeeds,
      ),
    );
  }

  String _dueSubtitle(DueEntry entry) {
    final base = entry.lastMet == null
        ? 'Never met · due ${ymd(entry.dueOn)}'
        : 'Last met ${ymd(entry.lastMet!)} · due ${ymd(entry.dueOn)}';
    final event = _nextEvents[entry.personId];
    return event == null
        ? base
        : '$base · ${event.summary} ${ymd(event.startAt)}';
  }

  Widget? _dueTrailing(DueEntry entry) {
    if (_nextEvents.containsKey(entry.personId)) {
      return const Text('scheduled', style: TextStyle(color: Colors.blueGrey));
    }
    final days = todayUtc().difference(entry.dueOn).inDays;
    if (days > 0) {
      return Text(
        '${days}d overdue',
        style: const TextStyle(color: Colors.red),
      );
    }
    return const Text('due today', style: TextStyle(color: Colors.orange));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('TOM — 1:1 tracker'),
        actions: [
          IconButton(
            key: const Key('export'),
            icon: const Icon(Icons.download),
            tooltip: 'Export JSON backup',
            onPressed: _export,
          ),
          // Named apart from the archived people's `restore-<id>` buttons,
          // which un-archive one person and write nothing else.
          IconButton(
            key: const Key('restore-backup'),
            icon: const Icon(Icons.upload),
            tooltip: 'Restore from JSON backup',
            onPressed: _restoreFromBackup,
          ),
          IconButton(
            key: const Key('feeds'),
            icon: const Icon(Icons.calendar_month),
            tooltip: 'Calendar feeds',
            onPressed: _openFeeds,
          ),
          IconButton(
            key: const Key('search'),
            icon: const Icon(Icons.search),
            tooltip: 'Search',
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => SearchScreen(tom: widget.tom)),
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _addPerson,
        icon: const Icon(Icons.person_add),
        label: const Text('Add person'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (_feedProblems() case final trouble?) ...[
            trouble,
            const SizedBox(height: 20),
          ],
          Text(
            'Due for a 1:1${_due.isEmpty ? '' : ' (${_due.length})'}',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          if (_due.isEmpty)
            const Padding(
              padding: EdgeInsets.all(12),
              child: Text('Nobody is due. 🎉'),
            ),
          for (final entry in _due)
            Card(
              child: ListTile(
                key: Key('due-${entry.personId}'),
                onTap: () => _openPerson(entry.personId),
                leading: const Icon(Icons.schedule),
                title: Text(entry.name),
                subtitle: Text(_dueSubtitle(entry)),
                trailing: _dueTrailing(entry),
              ),
            ),
          const SizedBox(height: 24),
          Text('People', style: Theme.of(context).textTheme.titleLarge),
          if (_people.isEmpty)
            const Padding(
              padding: EdgeInsets.all(12),
              child: Text('No people yet — add your first report below.'),
            ),
          for (final p in _people)
            Card(
              child: ListTile(
                onTap: () => _openPerson(p.id),
                leading: CircleAvatar(
                  backgroundColor: HSLColor.fromAHSL(
                    1.0,
                    (((p.colorSeed % 360) + 360) % 360).toDouble(),
                    0.5,
                    0.55,
                  ).toColor(),
                  child: Text(p.name.substring(0, 1).toUpperCase()),
                ),
                title: Text(p.name),
                subtitle: Text(
                  '${cadenceLabel(p.cadence)} · ${_openCounts[p.id] ?? 0} open items'
                  '${p.email == null ? '' : ' · ${p.email}'}',
                ),
              ),
            ),
          if (_archived.isNotEmpty) ...[
            const SizedBox(height: 24),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Archived (${_archived.length})',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                IconButton(
                  key: const Key('toggle-archived'),
                  icon: Icon(
                    _showArchived ? Icons.expand_less : Icons.expand_more,
                  ),
                  tooltip: _showArchived ? 'Hide archived' : 'Show archived',
                  onPressed: () =>
                      setState(() => _showArchived = !_showArchived),
                ),
              ],
            ),
            if (!_showArchived)
              const Padding(
                padding: EdgeInsets.all(12),
                child: Text(
                  'Out of the queue, but every meeting and item '
                  'stays searchable. Open the list to restore someone.',
                ),
              ),
            for (final p in _showArchived ? _archived : const <Person>[])
              Card(
                child: ListTile(
                  key: Key('archived-${p.id}'),
                  onTap: () => _openPerson(p.id),
                  leading: const Icon(Icons.archive),
                  title: Text(
                    p.name,
                    style: const TextStyle(color: Colors.grey),
                  ),
                  subtitle: Text(
                    '${cadenceLabel(p.cadence)} · '
                    '${_openCounts[p.id] ?? 0} open items',
                  ),
                  trailing: TextButton(
                    key: Key('restore-${p.id}'),
                    onPressed: () => _restore(p),
                    child: const Text('Restore'),
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }
}
