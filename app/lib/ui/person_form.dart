import 'package:flutter/material.dart';
import 'package:tom/src/rust/api/mirrors.dart';

/// The person form, shared by "add" (no [PersonFormDialog.initial]) and
/// "edit". The draft returned from [show] carries an existing person's
/// cadence anchor through untouched: `update_person` overwrites the anchor
/// column from the draft, so dropping it would silently re-anchor — and
/// un-anchor — someone whose cadence was already ticked.
class PersonFormDialog extends StatefulWidget {
  const PersonFormDialog({super.key, this.initial});

  final Person? initial;

  static Future<PersonDraft?> show(BuildContext context, {Person? initial}) {
    return showDialog<PersonDraft>(
      context: context,
      builder: (_) => PersonFormDialog(initial: initial),
    );
  }

  @override
  State<PersonFormDialog> createState() => _PersonFormDialogState();
}

class _PersonFormDialogState extends State<PersonFormDialog> {
  // The dialog owns its controllers — a caller that disposed them after
  // pop() would yank them out from under the exit transition.
  late final _name = TextEditingController(text: widget.initial?.name);
  late final _email = TextEditingController(text: widget.initial?.email);
  late final _team = TextEditingController(text: widget.initial?.team);
  late final _notes = TextEditingController(text: widget.initial?.notes);
  late Cadence _cadence = widget.initial?.cadence ?? Cadence.weekly;

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    _team.dispose();
    _notes.dispose();
    super.dispose();
  }

  String? _clean(TextEditingController c) =>
      c.text.trim().isEmpty ? null : c.text.trim();

  @override
  Widget build(BuildContext context) {
    final editing = widget.initial != null;
    return AlertDialog(
      title: Text(editing ? 'Edit person' : 'New person'),
      content: SizedBox(
        width: 320,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                key: const Key('person-name'),
                controller: _name,
                autofocus: true,
                decoration: const InputDecoration(labelText: 'Name'),
              ),
              TextField(
                key: const Key('person-email'),
                controller: _email,
                decoration: const InputDecoration(
                  labelText: 'Email (optional)',
                ),
              ),
              TextField(
                key: const Key('person-team'),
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
              TextField(
                key: const Key('person-notes'),
                controller: _notes,
                minLines: 1,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'Notes (optional)',
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('person-save'),
          onPressed: () => Navigator.pop(
            context,
            PersonDraft(
              name: _name.text.trim(),
              email: _clean(_email),
              team: _clean(_team),
              cadence: _cadence,
              cadenceAnchor: widget.initial?.cadenceAnchor,
              notes: _notes.text.trim(),
            ),
          ),
          child: Text(editing ? 'Save' : 'Add'),
        ),
      ],
    );
  }
}
