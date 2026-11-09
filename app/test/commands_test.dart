// The command layer: one declaration feeding both the native menu and the Dart
// key bindings, who answers a command when two screens could, and the keys
// themselves pressed against a running screen.
//
// Most of this runs without a macOS tree on purpose. `defaultTargetPlatform` is
// android inside `flutter test` even on this Mac, so `PlatformMenuBar` is never
// built and [CallbackShortcuts] is what answers the keys — which is the same
// fallback a host without App Kit gets, and the same one every other widget test
// in this directory has been relying on. The one test that does pretend to be
// macOS has to be on its own: the delegate that owns the single menu bar lives on
// the process-wide binding and only lets go when the bar is unmounted, so that
// test tears its own tree down before finishing.
//
// Native clicks are simulated at the channel, exactly as App Kit sends them:
// `Menu.selectedCallback` with an id out of the last description the platform was
// given. They are *fired* rather than awaited — the handler runs the command
// synchronously, and a command that opens a dialog would leave a fake-async await
// waiting on a frame that never comes.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tom/commands.dart';
import 'package:tom/feed_fetch.dart';
import 'package:tom/feed_refresh.dart';
import 'package:tom/src/rust/api.dart';
import 'package:tom/src/rust/api/mirrors.dart';
import 'package:tom/src/rust/frb_generated.dart';
import 'package:tom/ui/common.dart';
import 'package:tom/ui/feeds_screen.dart';
import 'package:tom/ui/home_screen.dart';
import 'package:tom/ui/restore_backup.dart';
import 'package:tom/ui/search_screen.dart';

/// The tree the app really runs: the command layer above [MaterialApp], so that a
/// screen below it claims commands the way it does on a real launch.
Widget appOf(TomCommandScope commands, Tom tom, {FeedRefresher? feeds}) =>
    TomCommandLayer(
      commands: commands,
      child: MaterialApp(
        home: TomHome(tom: tom, feeds: feeds),
      ),
    );

/// A ⌘-key press, in the order App Kit delivers one: the modifier goes down, the
/// letter is pressed, the modifier comes up.
/// ⌘-chord, pressed and released.
///
/// [settle] false pumps a couple of frames instead of settling, for the one case
/// where settling is not possible: a spinner animating while a fetch is being
/// withheld would keep `pumpAndSettle` waiting forever.
Future<void> press(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  bool shift = false,
  bool settle = true,
}) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
  if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(key);
  if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
  if (!settle) {
    // One frame for the handler's `setState`, one for whatever it reported.
    await tester.pump();
    await tester.pump();
    return;
  }
  await tester.pumpAndSettle();
}

/// Every item of a menu, group members included.
///
/// `PlatformMenuItem.descendants` deliberately does not walk into a
/// [PlatformMenuItemGroup] — it exists for the menu bar's own change detection —
/// so a test that wants *what the user sees* has to flatten the groups itself.
List<PlatformMenuItem> flatten(PlatformMenu menu) => [
  for (final item in menu.menus)
    if (item is PlatformMenuItemGroup) ...item.members else item,
];

PlatformMenu menuNamed(List<PlatformMenu> menus, String label) =>
    menus.firstWhere((menu) => menu.label == label);

/// An item by the words on it, searched through the groups.
PlatformMenuItem itemNamed(PlatformMenu menu, String label) =>
    flatten(menu).firstWhere((item) => item.label == label);

/// ⌘-key chords macOS answers for itself: the text bindings the Edit menu now
/// invokes on purpose, and the keys the provided items already carry. Our own
/// commands must live outside this set.
const reservedMacChords = <String>{
  'X',
  'C',
  'V',
  'A',
  'Z',
  '⇧Z',
  'M',
  '⇧M',
  'H',
  'Q',
  'W',
};

/// A chord the way the set above spells it. `keyLabel` spells a letter key as the
/// character it types, which is lower case; the set above is spelled in capitals
/// the way a menu does.
String chord(LogicalKeyboardKey key, {bool shift = false}) =>
    '${shift ? '⇧' : ''}${key.keyLabel.toUpperCase()}';

/// The same chord as an activator spells it — `Meta + Shift + Key F`.
///
/// Comparing activators by `==` would compare two `SingleActivator`s that mean
/// the same thing and report them unequal: the class carries no value equality,
/// so a menu built fresh on each rebuild never matches one built a moment ago.
/// The description is what a user would read off the menu, and so is the thing
/// worth asserting.
String chordOf(ShortcutActivator? activator) =>
    activator?.debugDescribeKeys() ?? 'no key';

/// The menu descriptions the platform was given, oldest first. The first one
/// every menu bar sends is the empty `clearMenus` of its own setup, so
/// [lastSent] is the one that says what is on screen now.
final sentMenus = <List<Object?>>[];

void mockMenuChannel() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(SystemChannels.menu, (call) async {
        expect(call.method, 'Menu.setMenus');
        sentMenus.add(((call.arguments! as Map)['0']! as List).cast<Object?>());
        return null;
      });
}

List<Object?> get lastSent => sentMenus.last;

/// One top-level menu out of the description the platform was given last.
///
/// Plain [Map] rather than `Map<String, Object?>`: the channel decodes JSON
/// objects as `Map<Object?, Object?>`, so casting to a narrower key type throws
/// on the way in — and nothing here needs a typed key anyway.
Map sentMenu(String label) =>
    lastSent.firstWhere((node) => (node as Map)['label'] == label) as Map;

/// The id the platform was told to call back with for this label, searching the
/// serialized tree the way App Kit walks it.
int? idFor(Object? node, String label) {
  if (node is! Map) return null;
  if (node['label'] == label) return node['id'] as int;
  for (final child in (node['children'] as List?) ?? const <Object?>[]) {
    final found = idFor(child, label);
    if (found != null) return found;
  }
  return null;
}

/// A native click on the menu item with this label.
Future<void> clickMenu(WidgetTester tester, String label) async {
  int? id;
  for (final top in lastSent) {
    id = idFor(top, label);
    if (id != null) break;
  }
  expect(
    id,
    isNotNull,
    reason: '$label is not in the menu the platform was given',
  );
  // StandardMethodCodec, because [SystemChannels.menu] is an
  // [OptionalMethodChannel] on the default codec — encoding it as JSON, which is
  // what several of the app's other channels do, arrives as "Message corrupted"
  // to a handler that is expecting the standard framing. The arguments are the
  // bare id, as the delegate reads them (`call.arguments as int`).
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(
        SystemChannels.menu.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('Menu.selectedCallback', id),
        ),
        (_) {},
      );
  await tester.pumpAndSettle();
}

/// How many items the platform is being asked to supply itself, in a subtree —
/// the difference between a menu bar TOM draws and one it merely names.
int providedAmong(Object? node) {
  if (node is! Map) return 0;
  final here = node.containsKey('platformProvidedMenu') ? 1 : 0;
  final below = (node['children'] as List?)?.fold<int>(
    0,
    (total, child) => total + providedAmong(child),
  );
  return here + (below ?? 0);
}

bool isDivider(Object? node) => node is Map && node['isDivider'] == true;

/// Snack bars queue rather than replace, so a message asserted after an earlier
/// one only means something once the earlier one has gone.
Future<void> dismissSnackBars(WidgetTester tester) async {
  ScaffoldMessenger.of(tester.element(find.byType(TomHome))).clearSnackBars();
  await tester.pumpAndSettle();
}

Tom withPerson(Tom tom, String name) {
  tom.createPerson(
    draft: PersonDraft(name: name, cadence: Cadence.none, notes: ''),
  );
  return tom;
}

List<String> names(Tom tom) => [
  for (final p in tom.listPeople(includeArchived: true)) p.name,
];

/// Databases on disk, made by the tests below and removed afterwards. A backup a
/// restore is pointed at is written beside its database, in the same directory,
/// so that it goes away with it too.
final tempDirs = <Directory>[];

(Tom, Directory) onDisk(String tag) {
  final dir = Directory.systemTemp.createTempSync('tom-commands-$tag');
  tempDirs.add(dir);
  return (Tom.openFile(path: '${dir.path}/tom.db'), dir);
}

void mockPanel(Object? Function() reply) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(openPanelChannel, (call) async {
        expect(call.method, 'open');
        return reply();
      });
}

String stamp(DateTime d) {
  final u = d.toUtc();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${u.year}${two(u.month)}${two(u.day)}'
      'T${two(u.hour)}${two(u.minute)}${two(u.second)}Z';
}

String ics(String summary, DateTime start, {String uid = 'e1@commands'}) => [
  'BEGIN:VCALENDAR',
  'BEGIN:VEVENT',
  'UID:$uid',
  'SUMMARY:$summary',
  'DTSTART:${stamp(start)}',
  'END:VEVENT',
  'END:VCALENDAR',
].join('\r\n');

/// A schedule that only fetches when asked: started, it would run passes on the
/// fake clock behind every assertion here, which is what the other feed tests are
/// for.
FeedRefresher schedule(Tom tom, {required http.Response Function() reply}) =>
    FeedRefresher(
      tom: tom,
      fetcher: FeedFetcher(client: MockClient((request) async => reply())),
    );

/// A schedule whose fetch answers only when [Completer] does, plus a count of the
/// requests that were made.
///
/// The only way to be *in the middle of a pass* in a test: a mock that answers at
/// once is finished before anything can observe it running, so a key pressed
/// afterwards reads as an ordinary refresh rather than as a refused second pass.
/// The count is what proves the refusal — a second pass would be a second request.
(FeedRefresher, Completer<http.Response>, int Function()) withheld(Tom tom) {
  var requests = 0;
  final gate = Completer<http.Response>();
  final feeds = FeedRefresher(
    tom: tom,
    fetcher: FeedFetcher(
      client: MockClient((request) async {
        requests++;
        return gate.future;
      }),
    ),
  );
  return (feeds, gate, () => requests);
}

void main() {
  // The pure tests below build menus and claims without a widget tree, and
  // `TomCommandScope` asks the scheduler which phase it is in before notifying —
  // so the binding has to exist even for a `test` that never pumps anything.
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    final dylib = File(
      '${Directory.current.path}/../target/debug/libtom_bridge.dylib',
    ).absolute;
    await RustLib.init(externalLibrary: ExternalLibrary.open(dylib.path));
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(openPanelChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.menu, null);
    debugDefaultTargetPlatformOverride = null;
    sentMenus.clear();
    for (final dir in tempDirs) {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    }
    tempDirs.clear();
  });

  group('what the commands are', () {
    test('every key is one macOS leaves to the application', () {
      for (final command in TomCommand.values) {
        final key = command.trigger;
        if (key == null) continue;
        expect(
          reservedMacChords,
          isNot(contains(chord(key, shift: command.shift))),
          reason: '${command.label} would take a chord macOS answers itself',
        );
        final activator = command.shortcut! as SingleActivator;
        expect(activator.trigger, key);
        expect(activator.meta, isTrue);
        expect(activator.shift, command.shift);
        // Control and Alt belong to the terminal and the input methods; nothing
        // here has any business taking either.
        expect(activator.control, isFalse);
        expect(activator.alt, isFalse);
      }
      // The one command with no key at all: ⌘Z belongs to the text field being
      // edited, and replacing the database is not what a person means by it.
      expect(TomCommand.undoRestore.trigger, isNull);
      expect(TomCommand.undoRestore.shortcut, isNull);
    });

    test('the keys and the menu are the same declaration', () {
      final scope = TomCommandScope();
      final keyed = TomCommand.values.where((c) => c.shortcut != null).toList();
      // One binding per keyed command, in the same order, and no two of them
      // describing one chord. Compared as descriptions rather than as activators
      // — see [chordOf] — which also means a duplicated chord shows up here as a
      // short set where the map itself would have quietly kept both copies.
      final chords = scope.bindings.keys.map(chordOf).toList();
      expect(chords, keyed.map((c) => chordOf(c.shortcut)));
      expect(chords.toSet(), hasLength(chords.length));

      // And a binding runs whoever holds the command *now*, rather than whoever
      // held it when the bindings were made.
      final heard = <String>[];
      scope.claim({
        for (final command in TomCommand.values)
          command: () async => heard.add(command.name),
      });
      final byChord = {
        for (final entry in scope.bindings.entries)
          chordOf(entry.key): entry.value,
      };
      for (final command in keyed) {
        byChord[chordOf(command.shortcut)]!();
      }
      expect(heard, keyed.map((c) => c.name));
    });

    test('the app’s own commands are in File and View, each exactly once', () {
      final menus = tomMenus(TomCommandScope());
      expect(menus.map((menu) => menu.label), [
        'TOM',
        'File',
        'Edit',
        'View',
        'Window',
      ]);

      // The application menu is macOS's own (About, Services, Hide, Quit) and the
      // window list is the system's: this app's work belongs to File and View,
      // where each command appears once, in the order the enum declares them.
      final own = [
        for (final label in ['File', 'View'])
          ...flatten(menuNamed(menus, label))
              .where((item) => item.label.isNotEmpty),
      ];
      expect(own.map((item) => item.label), [
        for (final command in TomCommand.values) command.label,
      ]);
      for (final command in TomCommand.values) {
        final item = own.firstWhere((item) => item.label == command.label);
        expect(item.tooltip, command.tooltip);
        expect(chordOf(item.shortcut), chordOf(command.shortcut));
      }
      // Nothing of ours in the menus the system fills: a labelled item there would
      // be a command in the one place macOS users do not look for the work.
      for (final label in ['TOM', 'Window']) {
        for (final item in flatten(menuNamed(menus, label))) {
          expect(item, isA<PlatformProvidedMenuItem>(), reason: label);
        }
      }
    });

    test('Edit carries the text set, on the keys text editing owns', () {
      final menus = tomMenus(TomCommandScope());
      final edit = flatten(menuNamed(menus, 'Edit'));
      expect(edit.map((item) => item.label), [
        'Undo',
        'Redo',
        'Cut',
        'Copy',
        'Paste',
        'Select All',
      ]);
      for (final item in edit) {
        // Enabled: the stock xib's Edit menu pointed at selectors the macOS
        // embedder never implemented, so it was grey furniture and these keys fell
        // through to Flutter. An installed menu bar consumes them first, which is
        // why they are live items here rather than an omission.
        expect(item.onSelected, isNotNull, reason: item.label);
        final activator = item.shortcut! as SingleActivator;
        expect(activator.meta, isTrue, reason: item.label);
        expect(
          reservedMacChords,
          contains(chord(activator.trigger, shift: activator.shift)),
          reason: '${item.label} is off the keys text editing owns',
        );
      }
    });
  });

  group('who answers', () {
    test('the last screen to claim a command answers it, and release hands it back', () async {
      final scope = TomCommandScope();
      final heard = <String>[];

      // Nothing claimed — a screen-only test with no command layer — is not an
      // error, just a key with nothing behind it.
      await scope.invoke(TomCommand.search);
      expect(heard, isEmpty);

      final home = scope.claim({
        TomCommand.search: () async => heard.add('home'),
      });
      final screen = scope.claim({
        TomCommand.search: () async => heard.add('screen'),
      });
      await scope.invoke(TomCommand.search);
      screen.release();
      // Released twice — a teardown that ran twice must not pop the claim of the
      // screen underneath as well.
      screen.release();
      await scope.invoke(TomCommand.search);
      expect(heard, ['screen', 'home']);

      home.release();
      await scope.invoke(TomCommand.search);
      expect(heard, ['screen', 'home']);
    });

    test('a claim is what the menu is rebuilt from', () {
      final scope = TomCommandScope();
      var rebuilds = 0;
      scope.addListener(() => rebuilds++);

      final claim = scope.claim({TomCommand.search: () async {}});
      expect(rebuilds, 1);
      claim.release();
      expect(rebuilds, 2);
    });

    test('a command the app cannot honour is greyed, and still answers when reached', () async {
      final scope = TomCommandScope();
      var runs = 0;
      scope.claim({TomCommand.undoRestore: () async => runs++});
      expect(
        itemNamed(
          menuNamed(tomMenus(scope), 'File'),
          'Undo Last Restore',
        ).onSelected,
        isNotNull,
      );

      scope.setAvailable(TomCommand.undoRestore, available: false);
      final file = menuNamed(tomMenus(scope), 'File');
      expect(
        flatten(file)
            .where((item) => item.onSelected == null)
            .map((item) => item.label),
        ['Undo Last Restore'],
        reason: 'only the command that cannot run goes grey',
      );
      // Saying it again changes nothing, and so costs no rebuild.
      var rebuilds = 0;
      scope.addListener(() => rebuilds++);
      scope.setAvailable(TomCommand.undoRestore, available: false);
      expect(rebuilds, 0);
      scope.setAvailable(TomCommand.undoRestore, available: true);
      expect(rebuilds, 1);

      // Reaching an unavailable command anyway is not refused: a key cannot be
      // greyed, and the handler is the one that knows what is actually true.
      scope.setAvailable(TomCommand.undoRestore, available: false);
      scope.invoke(TomCommand.undoRestore);
      expect(runs, 1);
    });

    test('an Edit item clicked with nothing to edit does nothing', () {
      final edit = flatten(menuNamed(tomMenus(TomCommandScope()), 'Edit'));
      // No tree at all: `primaryFocus` is null here, and a menu item can be
      // clicked in exactly that state — a freshly launched app nobody has clicked
      // in yet. The framework's own path for this is `primaryFocus!`.
      for (final item in edit) {
        expect(item.onSelected, isNotNull, reason: item.label);
        item.onSelected!();
      }
    });
  });

  group('the keys', () {
    testWidgets('⌘N opens the person form, and saving adds the person', (
      tester,
    ) async {
      final scope = TomCommandScope();
      final tom = Tom.openInMemory();
      await tester.pumpWidget(appOf(scope, tom));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('person-name')), findsNothing);

      // Before anything on screen has been touched: the window has focus and the
      // key answers.
      await press(tester, LogicalKeyboardKey.keyN);

      expect(find.byKey(const Key('person-name')), findsOneWidget);
      await tester.enterText(find.byKey(const Key('person-name')), 'Bob');
      await tester.tap(find.byKey(const Key('person-save')));
      await tester.pumpAndSettle();

      expect(find.text('Added Bob'), findsOneWidget);
      expect(names(tom), ['Bob']);
    });

    testWidgets('⌘F opens search once; again it only takes the caret', (
      tester,
    ) async {
      final scope = TomCommandScope();
      final tom = Tom.openInMemory();
      await tester.pumpWidget(appOf(scope, tom));
      await tester.pumpAndSettle();

      await press(tester, LogicalKeyboardKey.keyF);
      expect(find.byType(SearchScreen), findsOneWidget);

      // Take the caret out of the field, so the next press has something to do.
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      expect(
        FocusManager.instance.primaryFocus?.debugLabel,
        isNot('search query'),
      );

      await press(tester, LogicalKeyboardKey.keyF);
      // A second search screen on top of the one already showing is the one thing
      // this key must not do.
      expect(find.byType(SearchScreen), findsOneWidget);
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'search query');

      // And home gets the command back when the screen goes.
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pumpAndSettle();
      expect(find.byType(SearchScreen), findsNothing);
      await press(tester, LogicalKeyboardKey.keyF);
      expect(find.byType(SearchScreen), findsOneWidget);
    });

    testWidgets(
      '⌘⇧F opens the feeds screen once; again it takes the label field',
      (tester) async {
        final scope = TomCommandScope();
        final tom = Tom.openInMemory();
        await tester.pumpWidget(appOf(scope, tom));
        await tester.pumpAndSettle();

        await press(tester, LogicalKeyboardKey.keyF, shift: true);
        expect(find.byType(FeedsScreen), findsOneWidget);

        await press(tester, LogicalKeyboardKey.keyF, shift: true);
        expect(find.byType(FeedsScreen), findsOneWidget);
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'feed label');

        await tester.tap(find.byIcon(Icons.arrow_back));
        await tester.pumpAndSettle();
        await press(tester, LogicalKeyboardKey.keyF, shift: true);
        expect(find.byType(FeedsScreen), findsOneWidget);
      },
    );

    testWidgets('⌘R with no schedule says there is nothing to refresh', (
      tester,
    ) async {
      final scope = TomCommandScope();
      // No schedule at all — the shape every screen-only test has.
      await tester.pumpWidget(appOf(scope, Tom.openInMemory()));
      await tester.pumpAndSettle();

      await press(tester, LogicalKeyboardKey.keyR);

      expect(
        find.text('There is no feed schedule here to refresh'),
        findsOneWidget,
      );
    });

    testWidgets(
      '⌘R with nothing fetchable says so, and the feeds screen says the same',
      (tester) async {
        final scope = TomCommandScope();
        final tom = Tom.openInMemory();
        // A pasted feed has no source to ask, however much the key is pressed.
        tom.syncFeed(
          label: 'Pasted',
          kind: FeedSourceKind.file,
          source: '/tmp/work.ics',
          icsText: ics('Kickoff', todayUtc().add(const Duration(days: 3))),
        );
        final feeds = schedule(tom, reply: () => http.Response('nope', 503));

        await tester.pumpWidget(appOf(scope, tom, feeds: feeds));
        await tester.pumpAndSettle();

        await press(tester, LogicalKeyboardKey.keyR);
        expect(
          find.text('No URL feed is stored, so there is nothing to fetch'),
          findsOneWidget,
        );
        // Not in red: having nothing to fetch is not something that went wrong.
        expect(
          tester.widget<SnackBar>(find.byType(SnackBar)).backgroundColor,
          isNull,
        );

        await dismissSnackBars(tester);
        await press(tester, LogicalKeyboardKey.keyF, shift: true);
        expect(find.byType(FeedsScreen), findsOneWidget);

        // The screen's own claim answers it now, with the same honest line.
        await press(tester, LogicalKeyboardKey.keyR);
        expect(
          find.text('No URL feed is stored, so there is nothing to fetch'),
          findsOneWidget,
        );
      },
    );

    testWidgets('⌘R fetches a URL feed from wherever the user happens to be', (
      tester,
    ) async {
      final scope = TomCommandScope();
      final tom = Tom.openInMemory();
      final start = todayUtc().add(const Duration(days: 3));
      tom.syncFeed(
        label: 'Work',
        kind: FeedSourceKind.url,
        source: 'https://x/work.ics',
        icsText: ics('Kickoff', start),
      );
      final feeds = schedule(
        tom,
        reply: () => http.Response(
          ics(
            '1:1 Work',
            start.add(const Duration(days: 1)),
            uid: 'e2@commands',
          ),
          200,
        ),
      );

      await tester.pumpWidget(appOf(scope, tom, feeds: feeds));
      await tester.pumpAndSettle();
      // Home answers it here — nobody has opened the feeds screen.
      expect(find.byType(FeedsScreen), findsNothing);

      await press(tester, LogicalKeyboardKey.keyR);

      expect(find.textContaining('Work: 1 inserted'), findsOneWidget);
      expect(
        tom.upcomingEvents(withinDays: 14).map((e) => e.summary),
        contains('1:1 Work'),
      );
    });

    testWidgets('⌘R while a pass is already running says so', (tester) async {
      final scope = TomCommandScope();
      final tom = Tom.openInMemory();
      final start = todayUtc().add(const Duration(days: 3));
      tom.syncFeed(
        label: 'Work',
        kind: FeedSourceKind.url,
        source: 'https://x/work.ics',
        icsText: ics('Kickoff', start),
      );
      final (feeds, gate, requests) = withheld(tom);
      final body = ics('Kickoff', start, uid: 'e2@commands');

      await tester.pumpWidget(appOf(scope, tom, feeds: feeds));
      await tester.pumpAndSettle();
      await press(tester, LogicalKeyboardKey.keyF, shift: true);
      expect(find.byType(FeedsScreen), findsOneWidget);

      // A pass genuinely in flight, started by the schedule rather than by the
      // key, and still fetching because nothing has answered it yet.
      final inFlight = feeds.refreshPass(force: true);
      await tester.pump();
      expect(feeds.running, isTrue);
      expect(feeds.busyIds, isNotEmpty, reason: 'the feed card is spinning');

      // Pressed without settling: that spinner is waiting on the gate, so
      // settling here would wait for the fetch the test has not released.
      await press(tester, LogicalKeyboardKey.keyR, settle: false);
      expect(
        find.text('Already fetching — the spinners say which'),
        findsOneWidget,
      );

      // Let the fetch answer, and the pass finishes on its own.
      gate.complete(http.Response(body, 200));
      await inFlight;
      // The key did not start a second pass over the same feed: one request, the
      // one the schedule made.
      expect(requests(), 1);
      expect(feeds.running, isFalse);
      expect(feeds.busyIds, isEmpty);
      // Nothing is animating now, so settling is safe again — and it has to
      // happen, or the snack bar's own timer outlives the test.
      await tester.pumpAndSettle();
    });

    testWidgets(
      '⌘O asks the system for a file, and a dismissed panel says so',
      (tester) async {
        final scope = TomCommandScope();
        final tom = Tom.openInMemory();
        mockPanel(() => {'status': 'cancelled'});
        await tester.pumpWidget(appOf(scope, tom));
        await tester.pumpAndSettle();

        await press(tester, LogicalKeyboardKey.keyO);

        expect(find.text('Restore cancelled'), findsOneWidget);
        expect(find.byKey(const Key('restore-dialog')), findsNothing);
      },
    );

    testWidgets('a restore’s copy makes Undo Last Restore live', (
      tester,
    ) async {
      final (tom, dir) = onDisk('undo-live');
      withPerson(tom, 'Bob');
      final file = File('${dir.path}/alice.json')
        ..writeAsStringSync(
          withPerson(Tom.openInMemory(), 'Alice').exportJson(),
        );
      final scope = TomCommandScope();
      mockPanel(() => {'status': 'opened', 'path': file.path});
      await tester.pumpWidget(appOf(scope, tom));
      await tester.pumpAndSettle();

      // Nothing beside the database, so nothing to undo — the same reason the
      // amber card is absent.
      expect(scope.available(TomCommand.undoRestore), isFalse);

      await press(tester, LogicalKeyboardKey.keyO);
      await tester.tap(find.byKey(const Key('restore-confirm')));
      await tester.pumpAndSettle();
      expect(names(tom), ['Alice']);
      expect(
        File('${dir.path}/backups/before-restore.json').existsSync(),
        isTrue,
      );

      // The read that drew the card is the read that tells the menu.
      expect(scope.available(TomCommand.undoRestore), isTrue);
      expect(
        itemNamed(
          menuNamed(tomMenus(scope), 'File'),
          'Undo Last Restore',
        ).onSelected,
        isNotNull,
      );

      await dismissSnackBars(tester);
      // Keyless, so this is the menu's path: the callback App Kit would call.
      // Fired rather than awaited — the handler is waiting on the confirmation
      // this test has not accepted yet.
      scope.invoke(TomCommand.undoRestore);
      await tester.pumpAndSettle();
      expect(find.text('Undo the last restore?'), findsOneWidget);
      await tester.tap(find.byKey(const Key('restore-confirm')));
      await tester.pumpAndSettle();

      // What the restore destroyed is back.
      expect(names(tom), ['Bob']);
    });

    testWidgets('the Edit menu reaches the field that has focus', (
      tester,
    ) async {
      final scope = TomCommandScope();
      final tom = Tom.openInMemory();
      await tester.pumpWidget(appOf(scope, tom));
      await tester.pumpAndSettle();
      await press(tester, LogicalKeyboardKey.keyF);
      await tester.enterText(find.byKey(const Key('query')), 'hello');

      // Not a key press: the item's own callback, which is what App Kit calls when
      // its key equivalent matches. ⌘A on the keyboard goes to Flutter's text
      // shortcuts as it always did.
      final edit = menuNamed(tomMenus(scope), 'Edit');
      itemNamed(edit, 'Select All').onSelected!();
      await tester.pumpAndSettle();

      expect(
        tester
            .state<EditableTextState>(find.byType(EditableText))
            .textEditingValue,
        const TextEditingValue(
          text: 'hello',
          selection: TextSelection(baseOffset: 0, extentOffset: 5),
        ),
      );
    });
  });

  // The one test that asks for a macOS menu bar. Alone, because the delegate the
  // bar locks is the binding's, and it is only released when the bar goes away.
  group('the menu bar macOS is given', () {
    testWidgets('the last description is the live one, and a click runs it', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      mockMenuChannel();
      final scope = TomCommandScope();
      final tom = Tom.openInMemory();
      await tester.pumpWidget(appOf(scope, tom));
      await tester.pumpAndSettle();

      // The first description any bar sends is the empty one from its own setup;
      // what is on the menu bar now is the last, after the claims and the first
      // read have both been reported.
      expect(sentMenus.first, isEmpty);
      expect(lastSent.map((node) => (node as Map)['label']), [
        'TOM',
        'File',
        'Edit',
        'View',
        'Window',
      ]);

      // The system draws About, Services, Hide and Quit; the window list; and
      // Enter Full Screen. Everything else in the payload is ours.
      expect(providedAmong(sentMenu('TOM')), 6);
      expect(providedAmong(sentMenu('Window')), 3);
      expect(providedAmong(sentMenu('View')), 1);

      final rows = sentMenu('File')['children']! as List;
      expect(
        rows.where(isDivider),
        isNotEmpty,
        reason: 'groups became separators',
      );
      // Searched through the serialized children rather than through the widgets,
      // because what macOS was handed is the thing that has to be right: the key
      // equivalent and the enabled flag only exist once they have been serialized.
      Map rowOf(String menu, String label) =>
          (sentMenu(menu)['children']! as List).firstWhere(
            (node) => !isDivider(node) && (node as Map)['label'] == label,
          ) as Map;
      expect(
        rowOf('File', 'New Person…')['shortcutTrigger'],
        LogicalKeyboardKey.keyN.keyId,
      );
      expect(rowOf('File', 'New Person…')['shortcutModifiers'], 1); // ⌘
      expect(
        rowOf('File', 'New Person…')['tooltip'],
        TomCommand.addPerson.tooltip,
      );
      expect(
        rowOf('View', 'Calendar Feeds…')['shortcutModifiers'],
        3, // ⌘⇧
        reason: 'the shift travels to the menu, or the menu lies about the key',
      );
      // An in-memory database has nowhere to keep a copy, so there is nothing to
      // undo — and the item says so instead of answering with a failure.
      expect(rowOf('File', 'Restore from Backup…')['enabled'], isTrue);
      expect(rowOf('File', 'Undo Last Restore')['enabled'], isFalse);

      await clickMenu(tester, 'New Person…');
      expect(find.byKey(const Key('person-name')), findsOneWidget);

      // Letting go of the bar takes the menu with it, rather than leaving a dead
      // one on the platform.
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(sentMenus.last, isEmpty);

      // Given back inside the test rather than in `tearDown`: the binding checks
      // the foundation debug variables when the body returns, before any tear
      // down runs, and fails the test for a platform left claimed.
      debugDefaultTargetPlatformOverride = null;
    });
  });
}
