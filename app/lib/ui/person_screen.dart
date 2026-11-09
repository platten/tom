import 'package:flutter/material.dart';
import 'package:tom/src/rust/api.dart';
import 'package:tom/src/rust/api/mirrors.dart';
import 'package:tom/ui/common.dart';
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
  List<Meeting> _meetings = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    setState(() {
      _person = widget.tom.getPerson(id: widget.personId);
      _openItems = widget.tom.listOpenItemsForPerson(personId: widget.personId);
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
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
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
                leading: const Icon(Icons.handshake),
                title: Text(m.summary),
                subtitle: Text(
                  ymdHm(m.occurredAt) +
                      (m.durationMin == null ? '' : ' · ${m.durationMin} min') +
                      (m.channel == null ? '' : ' · ${m.channel}'),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
