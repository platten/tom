import 'dart:io';

import 'package:flutter/material.dart';
import 'package:tom/src/rust/api.dart';
import 'package:tom/src/rust/api/mirrors.dart';
import 'package:tom/src/rust/frb_generated.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init();
  runApp(MyApp(tom: openDefaultTom()));
}

/// File-backed database at `~/.tom/tom.db`, or in-memory when there is no
/// home directory.
Tom openDefaultTom() {
  final home =
      Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
  if (home == null) return Tom.openInMemory();
  final dir = Directory([home, '.tom'].join(Platform.pathSeparator))
    ..createSync(recursive: true);
  return Tom.openFile(
    path: [dir.path, 'tom.db'].join(Platform.pathSeparator),
  );
}

String ymd(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

class MyApp extends StatelessWidget {
  const MyApp({super.key, required this.tom});

  final Tom tom;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'TOM',
      theme: ThemeData(colorScheme: ColorScheme.fromSeed(seedColor: Colors.teal)),
      home: TomHome(tom: tom),
    );
  }
}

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
    final now = DateTime.now().toUtc();
    setState(() {
      _due = widget.tom.dueReport(
        today: DateTime.utc(now.year, now.month, now.day),
      );
      _people = widget.tom.listPeople(includeArchived: false);
      _openCounts = {
        for (final p in _people)
          p.id: widget.tom.openItemCount(personId: p.id),
      };
    });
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
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Could not add person: $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now().toUtc();
    final today = DateTime.utc(now.year, now.month, now.day);
    return Scaffold(
      appBar: AppBar(title: const Text('TOM — 1:1 tracker')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _addPerson,
        icon: const Icon(Icons.person_add),
        label: const Text('Add person'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('Due for a 1:1', style: Theme.of(context).textTheme.titleLarge),
          if (_due.isEmpty)
            const Padding(
              padding: EdgeInsets.all(12),
              child: Text('Nobody is due. 🎉'),
            ),
          for (final entry in _due)
            Card(
              child: ListTile(
                leading: const Icon(Icons.schedule),
                title: Text(entry.name),
                subtitle: Text(
                  entry.lastMet == null
                      ? 'Never met · due ${ymd(entry.dueOn)}'
                      : 'Last met ${ymd(entry.lastMet!)} · due ${ymd(entry.dueOn)}',
                ),
                trailing: entry.dueOn.isBefore(today)
                    ? const Text('overdue', style: TextStyle(color: Colors.red))
                    : null,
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
                  '${_cadenceLabel(p.cadence)} · ${_openCounts[p.id] ?? 0} open items'
                  '${p.email == null ? '' : ' · ${p.email}'}',
                ),
              ),
            ),
        ],
      ),
    );
  }
}

String _cadenceLabel(Cadence c) => switch (c) {
  Cadence.none => 'no cadence',
  Cadence.weekly => 'weekly',
  Cadence.biweekly => 'biweekly',
  Cadence.monthly => 'monthly',
};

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
