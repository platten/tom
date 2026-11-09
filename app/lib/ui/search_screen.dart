import 'package:flutter/material.dart';
import 'package:tom/commands.dart';
import 'package:tom/src/rust/api.dart';
import 'package:tom/src/rust/api/mirrors.dart';
import 'package:tom/ui/common.dart';
import 'package:tom/ui/person_screen.dart';

/// Free-text search across people, meetings and action items. Snippets come
/// from SQLite FTS5 with matches wrapped in `<mark>` tags; we render those
/// as highlighted spans.
class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key, required this.tom});

  final Tom tom;

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  String _query = '';
  SearchResults? _results;

  /// Owned rather than borrowed from the field: a `TextField`'s own state is
  /// private and does not implement `EditableTextState`, so reaching for the field
  /// through a typed `GlobalKey` trips that type assertion. A node made here is
  /// honest, and in a test identifiable by its label.
  final _queryFocus = FocusNode(debugLabel: 'search query');

  /// ⌘F is already reachable here, so the claim is not about getting this screen
  /// open — it is about what the key does once it is. Home's handler would push a
  /// second search screen on top of the one already showing, which is the one
  /// thing that key must not do; what the user wanted was the caret in the field.
  /// So the key reads as one command with one effect however many times it is
  /// pressed, and the screen underneath gets it back on pop.
  TomClaim? _claims;

  @override
  void initState() {
    super.initState();
    _claims = TomCommandLayer.maybeOf(context)?.claim({
      TomCommand.search: _answerSearch,
    });
  }

  @override
  void dispose() {
    // Before the node goes: a claim still held would be a handler bound to a
    // disposed state, and the screen underneath is waiting for that command back.
    _claims?.release();
    _queryFocus.dispose();
    super.dispose();
  }

  /// Asks for the caret instead of opening anything. Already focused, this does
  /// nothing at all, so pressing the key twice costs the same as once.
  Future<void> _answerSearch() async => _queryFocus.requestFocus();

  void _search(String value) {
    setState(() {
      _query = value;
      if (value.trim().isEmpty) {
        _results = null;
        return;
      }
      try {
        _results = widget.tom.search(query: value, limit: 30);
      } on Object catch (_) {
        // Malformed queries (e.g. whitespace-only) simply show nothing.
        _results = null;
      }
    });
  }

  Future<void> _openPerson(int id) {
    return Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PersonScreen(tom: widget.tom, personId: id),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final results = _results;
    return Scaffold(
      appBar: AppBar(
        title: TextField(
          key: const Key('query'),
          focusNode: _queryFocus,
          autofocus: true,
          onChanged: _search,
          decoration: const InputDecoration(
            hintText: 'Search people, meetings, items',
            border: InputBorder.none,
            icon: Icon(Icons.search),
          ),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (results == null)
            const Padding(
              padding: EdgeInsets.all(12),
              child: Text('Type to search everything TOM remembers.'),
            )
          else ...[
            if (results.people.isEmpty &&
                results.meetings.isEmpty &&
                results.items.isEmpty)
              Padding(
                padding: const EdgeInsets.all(12),
                child: Text('No matches for "$_query".'),
              ),
            if (results.people.isNotEmpty) ...[
              Text('People', style: Theme.of(context).textTheme.titleMedium),
              for (final hit in results.people)
                Card(
                  child: ListTile(
                    onTap: () => _openPerson(hit.person.id),
                    leading: const Icon(Icons.person),
                    title: Text(hit.person.name),
                    subtitle: _snippet(context, hit.snippet),
                  ),
                ),
            ],
            if (results.meetings.isNotEmpty) ...[
              Text('Meetings', style: Theme.of(context).textTheme.titleMedium),
              for (final hit in results.meetings)
                Card(
                  child: ListTile(
                    onTap: () => _openPerson(hit.meeting.personId),
                    leading: const Icon(Icons.handshake),
                    title: Text(hit.meeting.summary),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _snippet(context, hit.snippet),
                        Text(ymdHm(hit.meeting.occurredAt)),
                      ],
                    ),
                  ),
                ),
            ],
            if (results.items.isNotEmpty) ...[
              Text('Action items', style: Theme.of(context).textTheme.titleMedium),
              for (final hit in results.items)
                Card(
                  child: ListTile(
                    onTap: () => _openPerson(hit.item.personId),
                    leading: const Icon(Icons.checklist),
                    title: _snippet(context, hit.item.text),
                    subtitle: Text(_itemLabel(hit.item)),
                  ),
                ),
            ],
          ],
        ],
      ),
    );
  }
}

String _itemLabel(ActionItem item) => [
  switch (item.status) {
    ItemStatus.open => 'open',
    ItemStatus.done => 'done',
    ItemStatus.carried => 'carried',
  },
  if (item.pinned) 'pinned',
  'person ${item.personId}',
].join(' · ');

/// Renders an FTS5 snippet, turning `<mark>…</mark>` into highlighted spans.
/// Plain runs inherit the surrounding text style (e.g. the list tile's
/// subtitle style); only matches get bolded and tinted.
Widget _snippet(BuildContext context, String snippet) {
  final mark = TextStyle(
    fontWeight: FontWeight.bold,
    backgroundColor: Theme.of(context).colorScheme.tertiaryContainer,
  );
  final spans = <InlineSpan>[];
  var cursor = 0;
  for (final match in RegExp(r'<mark>(.*?)</mark>').allMatches(snippet)) {
    if (match.start > cursor) {
      spans.add(TextSpan(text: snippet.substring(cursor, match.start)));
    }
    spans.add(TextSpan(text: match.group(1), style: mark));
    cursor = match.end;
  }
  if (cursor < snippet.length) {
    spans.add(TextSpan(text: snippet.substring(cursor)));
  }
  return Text.rich(TextSpan(children: spans));
}
