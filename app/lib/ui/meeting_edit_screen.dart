import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tom/src/rust/api.dart';
import 'package:tom/src/rust/api/mirrors.dart';
import 'package:tom/ui/common.dart';

/// Fix up a logged 1:1: what happened, when, how long, and the notes. The
/// action items it spawned live on the person screen — deleting the meeting
/// does not delete them.
class MeetingEditScreen extends StatefulWidget {
  const MeetingEditScreen({
    super.key,
    required this.tom,
    required this.person,
    required this.meeting,
  });

  final Tom tom;
  final Person person;
  final Meeting meeting;

  @override
  State<MeetingEditScreen> createState() => _MeetingEditScreenState();
}

class _MeetingEditScreenState extends State<MeetingEditScreen> {
  // Wall-clock local time; the wire stores the absolute instant.
  late DateTime _when = widget.meeting.occurredAt.toLocal();

  late final TextEditingController _summary =
      TextEditingController(text: widget.meeting.summary);
  late final TextEditingController _notes =
      TextEditingController(text: widget.meeting.notesMd);
  late final TextEditingController _durationMin = TextEditingController(
    text: widget.meeting.durationMin?.toString() ?? '',
  );
  late final TextEditingController _channel =
      TextEditingController(text: widget.meeting.channel ?? '');

  @override
  void dispose() {
    _summary.dispose();
    _notes.dispose();
    _durationMin.dispose();
    _channel.dispose();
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
    final m = widget.meeting;

    try {
      // updateMeeting rewrites the whole row, so carry the identity fields
      // over untouched; the store stamps updated_at itself.
      widget.tom.updateMeeting(
        meeting: Meeting(
          id: m.id,
          personId: m.personId,
          occurredAt: _when,
          durationMin: durationMin,
          channel: channel.isEmpty ? null : channel,
          summary: summary,
          notesMd: _notes.text,
          createdAt: m.createdAt,
          updatedAt: m.updatedAt,
        ),
      );
      Navigator.pop(context, true);
    } on Object catch (e) {
      showError(context, e);
    }
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete this 1:1?'),
        content: Text(
          '“${widget.meeting.summary}” goes away. Action items it spawned '
          'stay on ${widget.person.name}’s list.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('confirm-delete'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      try {
        widget.tom.deleteMeeting(id: widget.meeting.id);
        Navigator.pop(context, true);
      } on Object catch (e) {
        showError(context, e);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('1:1 with ${widget.person.name}'),
        actions: [
          IconButton(
            key: const Key('delete'),
            icon: const Icon(Icons.delete_outline),
            tooltip: 'Delete meeting',
            onPressed: _delete,
          ),
        ],
      ),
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
          const SizedBox(height: 24),
          FilledButton.icon(
            key: const Key('save'),
            icon: const Icon(Icons.check),
            label: const Text('Save changes'),
            onPressed: _save,
          ),
        ],
      ),
    );
  }
}
