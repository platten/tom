// Export coverage: the app-bar button's three endings, all driven through a
// mock handler for the save-panel channel (which only the macOS runner
// implements — an unmocked channel never replies at all inside the fake-async
// test zone, so each ending has to be handed in). The first mock throws
// MissingPluginException the way a runner without the channel would, and the
// fallback's temp-dir file is then read back off disk for real.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tom/src/rust/api.dart';
import 'package:tom/src/rust/api/mirrors.dart';
import 'package:tom/src/rust/frb_generated.dart';
import 'package:tom/ui/common.dart';
import 'package:tom/ui/export_backup.dart';
import 'package:tom/ui/home_screen.dart';

Tom seeded() {
  final tom = Tom.openInMemory();
  final alice = tom.createPerson(
    draft: PersonDraft(
      name: 'Alice',
      email: 'alice@example.com',
      cadence: Cadence.weekly,
      notes: '',
    ),
  );
  tom.createMeeting(
    draft: MeetingDraft(
      personId: alice.id,
      occurredAt: DateTime.utc(2026, 10, 20, 10),
      summary: 'Sync',
      notesMd: '',
      newActionItems: const ['ship it'],
    ),
  );
  return tom;
}

void main() {
  setUpAll(() async {
    final dylib = File(
      '${Directory.current.path}/../target/debug/libtom_bridge.dylib',
    ).absolute;
    await RustLib.init(externalLibrary: ExternalLibrary.open(dylib.path));
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(savePanelChannel, null);
  });

  Future<void> pumpHome(WidgetTester tester, Tom tom) async {
    await tester.pumpWidget(MaterialApp(home: TomHome(tom: tom)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('export')));
    await tester.pumpAndSettle();
  }

  File todayExport() => File(
        '${Directory.systemTemp.path}/tom-export-${ymd(todayUtc())}.json',
      );

  testWidgets('no panel on this host → JSON backup lands in the temp dir',
      (tester) async {
    // A leftover from an earlier run must not stand in for today's write.
    if (todayExport().existsSync()) todayExport().deleteSync();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(savePanelChannel, (call) async {
      throw MissingPluginException('no runner implements tom/save_panel');
    });

    await pumpHome(tester, seeded());

    expect(find.textContaining('Exported to '), findsOneWidget);

    final file = todayExport();
    expect(file.existsSync(), isTrue);
    final doc = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    expect(doc['version'], 1);
    expect((doc['exported_at'] as String).endsWith('Z'), isTrue);
    expect((doc['people'] as List).single['name'], 'Alice');
    expect((doc['meetings'] as List).single['summary'], 'Sync');
    expect((doc['action_items'] as List).single['status'], 'open');
    expect(doc['calendar_feeds'], isEmpty);
    expect(doc['calendar_events'], isEmpty);
  });

  testWidgets('a panel that saves reports the chosen path', (tester) async {
    final chosen = '${Directory.systemTemp.path}/chosen-by-user.json';
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(savePanelChannel, (call) async {
      expect(call.method, 'save');
      final args = call.arguments as Map<Object?, Object?>;
      expect(args['suggestedName'], 'tom-export-${ymd(todayUtc())}.json');
      // The panel writes, so a saved path implies a readable file.
      File(chosen).writeAsStringSync(args['text'] as String);
      return {'status': 'saved', 'path': chosen};
    });

    await pumpHome(tester, seeded());

    expect(find.textContaining('Exported to $chosen'), findsOneWidget);
    final doc =
        jsonDecode(File(chosen).readAsStringSync()) as Map<String, dynamic>;
    expect(doc['version'], 1);
  });

  testWidgets('a cancelled panel writes nothing', (tester) async {
    if (todayExport().existsSync()) todayExport().deleteSync();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(savePanelChannel, (call) async {
      return {'status': 'cancelled'};
    });

    await pumpHome(tester, seeded());

    expect(find.text('Export cancelled'), findsOneWidget);
    expect(todayExport().existsSync(), isFalse);
  });
}
