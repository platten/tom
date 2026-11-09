import 'package:flutter/material.dart';
import 'package:tom/src/rust/api.dart';
import 'package:tom/src/rust/api/mirrors.dart';
import 'package:tom/ui/common.dart';
import 'package:tom/ui/feeds_screen.dart';
import 'package:tom/ui/person_screen.dart';
import 'package:tom/ui/search_screen.dart';

class TomHome extends StatefulWidget {
  const TomHome({super.key, required this.tom});

  final Tom tom;

  @override
  State<TomHome> createState() => _TomHomeState();
}

class _TomHomeState extends State<TomHome> {
  List<DueEntry> _due = const [];
  List<Person> _people = const [];
  Map<int, int> _openCounts = const {};
  Map<int, CalendarEvent> _nextEvents = const {};

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void dispose() {
    widget.tom.dispose();
    super.dispose();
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
    setState(() {
      _due = due;
      _nextEvents = nextEvents;
      _people = widget.tom.listPeople(includeArchived: false);
      _openCounts = {
        for (final p in _people)
          p.id: widget.tom.openItemCount(personId: p.id),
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
      MaterialPageRoute(builder: (_) => FeedsScreen(tom: widget.tom)),
    );
    // A feed synced while we were away changes who counts as scheduled.
    if (mounted) _refresh();
  }

  Future<void> _addPerson() async {
    final draft = await showDialog<PersonDraft>(
      context: context,
      builder: (_) => const _AddPersonDialog(),
    );
    if (draft == null || !mounted) return;
    try {
      final created = widget.tom.createPerson(draft: draft);
      _refresh();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Added ${created.name}')),
      );
    } on Object catch (e) {
      showError(context, e);
    }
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
              MaterialPageRoute(
                builder: (_) => SearchScreen(tom: widget.tom),
              ),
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
        ],
      ),
    );
  }
}

class _AddPersonDialog extends StatefulWidget {
  const _AddPersonDialog();

  @override
  State<_AddPersonDialog> createState() => _AddPersonDialogState();
}

class _AddPersonDialogState extends State<_AddPersonDialog> {
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _team = TextEditingController();
  Cadence _cadence = Cadence.weekly;

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    _team.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('New person'),
      content: SizedBox(
        width: 320,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _name,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Name'),
            ),
            TextField(
              controller: _email,
              decoration: const InputDecoration(labelText: 'Email (optional)'),
            ),
            TextField(
              controller: _team,
              decoration: const InputDecoration(labelText: 'Team (optional)'),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<Cadence>(
              initialValue: _cadence,
              items: const [
                DropdownMenuItem(
                  value: Cadence.none,
                  child: Text('No cadence'),
                ),
                DropdownMenuItem(
                  value: Cadence.weekly,
                  child: Text('Weekly'),
                ),
                DropdownMenuItem(
                  value: Cadence.biweekly,
                  child: Text('Biweekly'),
                ),
                DropdownMenuItem(
                  value: Cadence.monthly,
                  child: Text('Monthly'),
                ),
              ],
              onChanged: (v) => setState(() => _cadence = v ?? _cadence),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(
            context,
            PersonDraft(
              name: _name.text.trim(),
              email: _email.text.trim().isEmpty ? null : _email.text.trim(),
              team: _team.text.trim().isEmpty ? null : _team.text.trim(),
              cadence: _cadence,
              notes: '',
            ),
          ),
          child: const Text('Add'),
        ),
      ],
    );
  }
}
