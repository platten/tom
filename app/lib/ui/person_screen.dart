import 'package:flutter/material.dart';
import 'package:tom/src/rust/api.dart';
import 'package:tom/src/rust/api/mirrors.dart';
import 'package:tom/ui/common.dart';
import 'package:tom/ui/meeting_edit_screen.dart';
import 'package:tom/ui/person_form.dart';
import 'package:tom/ui/record_screen.dart';

class PersonScreen extends StatefulWidget {
  const PersonScreen({super.key, required this.tom, required this.personId});

  final Tom tom;
  final int personId;

  @override
  State<PersonScreen> createState() => _PersonScreenState();
}

class _PersonScreenState extends State<PersonScreen> {
  late Person _person;
  List<ActionItem> _openItems = const [];
  List<ActionItem> _doneItems = const [];
  List<Meeting> _meetings = const [];
  CalendarEvent? _nextEvent;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    setState(() {
      _person = widget.tom.getPerson(id: widget.personId);
      _openItems = widget.tom.listOpenItemsForPerson(personId: widget.personId);
      _doneItems = widget.tom.listDoneItemsForPerson(personId: widget.personId);
      _nextEvent = widget.tom.nextEventForPerson(personId: widget.personId);
      _meetings = widget.tom.listMeetings(
        personId: widget.personId,
        offset: 0,
        limit: 20,
      );
    });
  }

  void _mutate(void Function() action) {
    try {
      action();
      _load();
    } on Object catch (e) {
      showError(context, e);
    }
  }

  Future<void> _recordMeeting() async {
    final recorded = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => RecordMeetingScreen(tom: widget.tom, person: _person),
      ),
    );
    if (recorded == true && mounted) _load();
  }

  Future<void> _editMeeting(Meeting meeting) async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => MeetingEditScreen(
          tom: widget.tom,
          person: _person,
          meeting: meeting,
        ),
      ),
    );
    if (changed == true && mounted) _load();
  }

  Future<void> _editPerson() async {
    final draft = await PersonFormDialog.show(context, initial: _person);
    if (draft == null || !mounted) return;
    _mutate(() => widget.tom.updatePerson(id: _person.id, draft: draft));
  }

  Future<void> _archive() async {
    final p = _person;
    final sure = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Archive ${p.name}?'),
        content: const Text(
          'They leave the due queue and the people list, but every meeting, '
          'item and note stays — and stays searchable.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('confirm-archive'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Archive'),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    try {
      widget.tom.setPersonArchived(id: p.id, archived: true);
    } on Object catch (e) {
      showError(context, e);
      return;
    }
    // The screen's subject just left the list it came from; go home, where
    // _openPerson's refresh will show the Archived section.
    Navigator.of(context).pop();
  }

  void _unarchive() {
    _mutate(() => widget.tom.setPersonArchived(id: _person.id, archived: false));
  }

  Future<void> _editItem(ActionItem item) async {
    // The dialog owns its TextEditingController — disposing one here would
    // yank it out from under the still-animating exit transition.
    final text = await showDialog<String>(
      context: context,
      builder: (_) => _ItemEditDialog(initialText: item.text),
    );
    if (text == null || !mounted) return;
    if (text.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('An item needs text')),
      );
      return;
    }
    _mutate(() => widget.tom.editItemText(id: item.id, text: text));
  }

  @override
  Widget build(BuildContext context) {
    final p = _person;
    return Scaffold(
      appBar: AppBar(
        title: Text(p.name),
        actions: [
          IconButton(
            key: const Key('record-meeting'),
            icon: const Icon(Icons.event_note),
            tooltip: 'Record meeting',
            onPressed: _recordMeeting,
          ),
          IconButton(
            key: const Key('edit-person'),
            icon: const Icon(Icons.edit_outlined),
            tooltip: 'Edit person',
            onPressed: _editPerson,
          ),
          if (!p.isArchived)
            IconButton(
              key: const Key('archive-person'),
              icon: const Icon(Icons.archive_outlined),
              tooltip: 'Archive',
              onPressed: _archive,
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (p.isArchived)
            Card(
              color: Colors.blueGrey.shade50,
              child: ListTile(
                leading: const Icon(Icons.archive),
                title: const Text('Archived — out of the queue'),
                subtitle: const Text(
                  'History stays intact. Restore to put them back in the list.',
                ),
                trailing: TextButton(
                  key: const Key('unarchive-person'),
                  onPressed: _unarchive,
                  child: const Text('Restore'),
                ),
              ),
            ),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    cadenceLabel(p.cadence) +
                        (p.cadenceAnchor == null
                            ? ''
                            : ' · anchored ${ymd(p.cadenceAnchor!)}') +
                        (p.team == null ? '' : ' · ${p.team}'),
                  ),
                  if (p.email != null) Text(p.email!),
                  if (_nextEvent != null)
                    Text(
                      'Next up: ${_nextEvent!.summary} · '
                      '${ymdHm(_nextEvent!.startAt)}',
                    ),
                  if (p.notes.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(p.notes),
                  ],
                ],
              ),
            ),
          ),
          Text(
            'Open items',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          if (_openItems.isEmpty)
            const Padding(
              padding: EdgeInsets.all(12),
              child: Text('Nothing open. 🎉'),
            ),
          for (final item in _openItems)
            Card(
              child: ListTile(
                title: Text(item.text),
                subtitle: Text(
                  [
                    if (item.carriedFromId != null)
                      'carried ×${item.carryCount}'
                    else
                      'new',
                    if (item.pinned) 'pinned',
                  ].join(' · '),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      icon: const Icon(Icons.check_circle_outline),
                      tooltip: 'Complete',
                      onPressed: () =>
                          _mutate(() => widget.tom.completeItem(id: item.id)),
                    ),
                    IconButton(
                      icon: const Icon(Icons.forward),
                      tooltip: 'Carry over',
                      onPressed: () =>
                          _mutate(() => widget.tom.carryItem(id: item.id)),
                    ),
                    IconButton(
                      icon: Icon(
                        item.pinned ? Icons.push_pin : Icons.push_pin_outlined,
                      ),
                      tooltip: 'Pin/unpin',
                      onPressed: () => _mutate(
                        () => widget.tom.setItemPinned(
                          id: item.id,
                          pinned: !item.pinned,
                        ),
                      ),
                    ),
                    IconButton(
                      key: Key('edit-item-${item.id}'),
                      icon: const Icon(Icons.edit_outlined),
                      tooltip: 'Edit text',
                      onPressed: () => _editItem(item),
                    ),
                  ],
                ),
              ),
            ),
          const SizedBox(height: 24),
          Text(
            'Recent meetings',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          if (_meetings.isEmpty)
            const Padding(
              padding: EdgeInsets.all(12),
              child: Text('No meetings yet — log the first 1:1 '
                  'with the button above.'),
            ),
          for (final m in _meetings)
            Card(
              child: ListTile(
                key: Key('meeting-${m.id}'),
                leading: const Icon(Icons.handshake),
                title: Text(m.summary),
                subtitle: Text(
                  ymdHm(m.occurredAt) +
                      (m.durationMin == null ? '' : ' · ${m.durationMin} min') +
                      (m.channel == null ? '' : ' · ${m.channel}'),
                ),
                trailing: const Icon(Icons.edit_outlined),
                onTap: () => _editMeeting(m),
              ),
            ),
          const SizedBox(height: 24),
          Text(
            'Recently done',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          if (_doneItems.isEmpty)
            const Padding(
              padding: EdgeInsets.all(12),
              child: Text('Nothing completed yet.'),
            ),
          for (final item in _doneItems.take(20))
            Card(
              child: ListTile(
                title: Text(
                  item.text,
                  style: const TextStyle(decoration: TextDecoration.lineThrough),
                ),
                subtitle: Text(
                  item.doneAt == null ? 'done' : 'done ${ymdHm(item.doneAt!)}',
                ),
                trailing: IconButton(
                  key: Key('reopen-${item.id}'),
                  icon: const Icon(Icons.replay),
                  tooltip: 'Reopen',
                  onPressed: () =>
                      _mutate(() => widget.tom.reopenItem(id: item.id)),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ItemEditDialog extends StatefulWidget {
  const _ItemEditDialog({required this.initialText});

  final String initialText;

  @override
  State<_ItemEditDialog> createState() => _ItemEditDialogState();
}

class _ItemEditDialogState extends State<_ItemEditDialog> {
  late final TextEditingController _text =
      TextEditingController(text: widget.initialText);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Edit item'),
      content: TextField(
        key: const Key('item-edit'),
        controller: _text,
        autofocus: true,
        decoration: const InputDecoration(hintText: 'Who does what by when?'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('item-edit-save'),
          onPressed: () => Navigator.pop(context, _text.text.trim()),
          child: const Text('Save'),
        ),
      ],
    );
  }
}
