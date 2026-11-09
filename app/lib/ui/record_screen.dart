import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tom/src/rust/api.dart';
import 'package:tom/src/rust/api/mirrors.dart';
import 'package:tom/ui/common.dart';

/// Log a 1:1: when it happened, the notes, and the action items it spawned.
class RecordMeetingScreen extends StatefulWidget {
  const RecordMeetingScreen({
    super.key,
    required this.tom,
    required this.person,
  });

  final Tom tom;
  final Person person;

  @override
  State<RecordMeetingScreen> createState() => _RecordMeetingScreenState();
}

class _RecordMeetingScreenState extends State<RecordMeetingScreen> {
  // Wall-clock local time; the wire stores the absolute instant.
  DateTime _when = DateTime.now();

  final _summary = TextEditingController();
  final _notes = TextEditingController();
  final _durationMin = TextEditingController();
  final _channel = TextEditingController();
  final _items = <TextEditingController>[];

  @override
  void initState() {
    super.initState();
    _items.add(TextEditingController());
  }

  @override
  void dispose() {
    _summary.dispose();
    _notes.dispose();
    _durationMin.dispose();
    _channel.dispose();
    for (final c in _items) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _pickDate() async {
    final date = await showDatePicker(
      context: context,
      initialDate: _when,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
    );
    if (date != null && mounted) {
      setState(
        () => _when = DateTime(
          date.year,
          date.month,
          date.day,
          _when.hour,
          _when.minute,
        ),
      );
    }
  }

  Future<void> _pickTime() async {
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_when),
    );
    if (time != null && mounted) {
      setState(
        () =>
            _when = DateTime(_when.year, _when.month, _when.day, time.hour, time.minute),
      );
    }
  }

  void _save() {
    final summary = _summary.text.trim();
    if (summary.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('A summary is required')));
      return;
    }
    final durationText = _durationMin.text.trim();
    final durationMin = durationText.isEmpty ? null : int.tryParse(durationText);
    if (durationText.isNotEmpty && durationMin == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Duration must be a number')));
      return;
    }
    final channel = _channel.text.trim();
    final newActionItems = [
      for (final controller in _items) controller.text.trim(),
    ].where((text) => text.isNotEmpty).toList();

    try {
      widget.tom.createMeeting(
        draft: MeetingDraft(
          personId: widget.person.id,
          occurredAt: _when,
          durationMin: durationMin,
          channel: channel.isEmpty ? null : channel,
          summary: summary,
          notesMd: _notes.text,
          newActionItems: newActionItems,
        ),
      );
      Navigator.pop(context, true);
    } on Object catch (e) {
      showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('1:1 with ${widget.person.name}')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Row(
            children: [
              TextButton.icon(
                key: const Key('pick-date'),
                icon: const Icon(Icons.calendar_today),
                label: Text(ymd(_when)),
                onPressed: _pickDate,
              ),
              TextButton.icon(
                key: const Key('pick-time'),
                icon: const Icon(Icons.access_time),
                label: Text(
                  '${_when.hour.toString().padLeft(2, '0')}:'
                  '${_when.minute.toString().padLeft(2, '0')}',
                ),
                onPressed: _pickTime,
              ),
            ],
          ),
          TextField(
            key: const Key('summary'),
            controller: _summary,
            autofocus: true,
            decoration: const InputDecoration(labelText: 'Summary'),
          ),
          TextField(
            key: const Key('duration'),
            controller: _durationMin,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: const InputDecoration(labelText: 'Duration (minutes)'),
          ),
          TextField(
            key: const Key('channel'),
            controller: _channel,
            decoration: const InputDecoration(
              labelText: 'Channel (optional)',
              hintText: 'e.g. video call, office kitchen',
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'What did you talk about?',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          TextField(
            key: const Key('notes'),
            controller: _notes,
            maxLines: null,
            minLines: 4,
            decoration: const InputDecoration(
              border: OutlineInputBorder(),
              hintText: 'Markdown notes',
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'Action items',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          for (var i = 0; i < _items.length; i++)
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: Key('item-$i'),
                    controller: _items[i],
                    decoration: InputDecoration(
                      hintText: 'Who does what by when?',
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.remove_circle_outline),
                  tooltip: 'Remove item',
                  onPressed: _items.length == 1
                      ? null
                      : () => setState(() => _items.removeAt(i).dispose()),
                ),
              ],
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const Key('add-item'),
              icon: const Icon(Icons.add),
              label: const Text('Add another item'),
              onPressed: () => setState(
                () => _items.add(TextEditingController()),
              ),
            ),
          ),
          const SizedBox(height: 24),
          FilledButton.icon(
            key: const Key('save'),
            icon: const Icon(Icons.check),
            label: const Text('Save meeting'),
            onPressed: _save,
          ),
        ],
      ),
    );
  }
}
