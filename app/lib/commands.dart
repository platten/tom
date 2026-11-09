/// The commands reachable from the menu bar and the keyboard: what they are, who
/// is answering them right now, and the macOS menu bar built out of them.
///
/// A command is declared once ([TomCommand]) and both halves read the same
/// declaration — [TomCommand.shortcut] becomes the native menu item's displayed
/// key equivalent *and* the [CallbackShortcuts] binding that answers those keys
/// where there is no native menu (a host without App Kit, and every widget test).
/// Writing them out twice is how a menu ends up lying about the keys it answers.
///
/// The two halves fire in a different order on macOS, which is worth knowing
/// before changing either: an `NSMenuItem` key equivalent is matched by App Kit
/// *before* the key event reaches the Flutter view, so once the menu is installed
/// its own callback is what runs, and [CallbackShortcuts] is the fallback rather
/// than a second path that could answer the same key twice.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// A command the user can reach from the menu bar or the keyboard, in the order
/// the menus show them.
enum TomCommand {
  addPerson(
    'New Person…',
    'Add someone to your reports',
    LogicalKeyboardKey.keyN,
  ),
  exportBackup(
    'Export Backup…',
    'Write everything to a JSON file you keep yourself',
    LogicalKeyboardKey.keyE,
  ),
  restoreBackup(
    'Restore from Backup…',
    'Replace every row with the contents of a JSON backup',
    LogicalKeyboardKey.keyO,
  ),
  // No key, deliberately. ⌘Z belongs to the text field being edited — this
  // replaces the whole database, which is not what a person expects a key they
  // may have pressed in a text box to do — and it is offered greyed out when
  // there is nothing to undo rather than bound to a letter nobody would guess.
  undoRestore(
    'Undo Last Restore',
    'Put back what the last restore replaced',
    null,
  ),
  search(
    'Search…',
    'Find people, meetings and items by text',
    LogicalKeyboardKey.keyF,
  ),
  calendarFeeds(
    'Calendar Feeds…',
    'Sync the calendars your 1:1s come from',
    LogicalKeyboardKey.keyF,
    shift: true,
  ),
  refreshFeeds(
    'Refresh Feeds Now',
    'Ask every URL feed for its calendar again, without waiting for the schedule',
    LogicalKeyboardKey.keyR,
  );

  const TomCommand(
    this.label,
    this.tooltip,
    this.trigger, {
    this.shift = false,
  });

  /// As macOS writes it: an ellipsis on anything that asks a question first.
  final String label;

  /// The menu's help text — what the command is for, not a restatement of its
  /// name, since that is the part a menu cannot show by other means.
  final String tooltip;

  /// The letter this command answers, or `null` for a keyless one. Always with
  /// ⌘, and with ⌘⇧ when [shift] says so: the letters here (N, E, O, F, R) are
  /// deliberately ones macOS leaves to the application — its own text bindings
  /// cover ⌘X, ⌘C, ⌘V, ⌘A and ⌘Z, which belong to the field being edited.
  final LogicalKeyboardKey? trigger;

  final bool shift;

  /// The one declaration both halves use: serialized into the menu item's key
  /// equivalent, and asked directly by [CallbackShortcuts].
  MenuSerializableShortcut? get shortcut {
    final key = trigger;
    return key == null ? null : SingleActivator(key, meta: true, shift: shift);
  }
}

/// Who answers each command right now, and whether the app can honour it at all.
///
/// Menus are not widgets: the native menu bar is one flat description handed over
/// whenever it changes, so a screen cannot own its items the way it owns its
/// buttons. This is what that description is built from, and the place a pushed
/// screen says *this one is mine* — see [claim].
class TomCommandScope extends ChangeNotifier {
  /// Handlers per command, in the order they claimed: the last one answers, so
  /// that ⌘F on the search screen puts the caret back in its own field instead of
  /// pushing a second search screen on top of the first.
  final Map<TomCommand, List<Future<void> Function()>> _claims = {};

  /// Commands the app knows it cannot honour right now, greyed out in the menu.
  final Set<TomCommand> _unavailable = {};

  /// Takes over [handlers] for as long as the returned claim is held — which a
  /// [StatefulWidget] releases in `dispose`, exactly as it releases a listener.
  TomClaim claim(Map<TomCommand, Future<void> Function()> handlers) {
    handlers.forEach((command, handler) {
      _claims.putIfAbsent(command, () => []).add(handler);
    });
    _changed();
    return TomClaim._(this, handlers);
  }

  void _unclaim(Map<TomCommand, Future<void> Function()> handlers) {
    handlers.forEach((command, handler) {
      final stack = _claims[command];
      stack?.remove(handler);
      if (stack != null && stack.isEmpty) _claims.remove(command);
    });
    _changed();
  }

  /// Greyed out in the menu while false.
  ///
  /// Kept for the one command that can be unavailable *for a reason the app
  /// knows*: with no copy beside the database there is nothing to undo.
  /// Everything else that cannot run says so when it is reached — a feed pass
  /// already in flight, or no URL feed stored, is true for a moment and false the
  /// next, and a handler that explains beats a greyed item that guesses.
  void setAvailable(TomCommand command, {required bool available}) {
    if (available == !_unavailable.contains(command)) return;
    if (available) {
      _unavailable.remove(command);
    } else {
      _unavailable.add(command);
    }
    _changed();
  }

  bool available(TomCommand command) => !_unavailable.contains(command);

  /// Runs the command, as whoever is showing the screen would do it.
  ///
  /// Unavailability is deliberately *not* checked here: a key binding cannot be
  /// greyed out, and a command with nothing to act on has a handler that says so —
  /// which is also the only honest answer when the file behind "Undo Last
  /// Restore" was deleted by hand between the menu being drawn and the click.
  /// A command nobody claimed (a screen-only test with no command layer above it)
  /// has nothing to run, and is not an error.
  Future<void> invoke(TomCommand command) async {
    final stack = _claims[command];
    if (stack == null || stack.isEmpty) return;
    await stack.last();
  }

  /// Bindings for [CallbackShortcuts]: every command with a key, pointed at
  /// whoever is answering it now — the callback resolves the claim when pressed,
  /// so a screen that claimed a command is answered from the moment it exists.
  Map<ShortcutActivator, VoidCallback> get bindings {
    final out = <ShortcutActivator, VoidCallback>{};
    for (final command in TomCommand.values) {
      final activator = command.shortcut;
      if (activator != null) out[activator] = () => invoke(command);
    }
    return out;
  }

  /// Tells whoever renders the menus that the description changed.
  ///
  /// Deferred while the tree is building: a pushed screen claims its commands in
  /// `initState`, and that runs *inside* the Navigator's build, so notifying from
  /// there would be a `markNeedsBuild` on an ancestor mid-build. Nothing on
  /// screen is drawn from this object — only the native menu bar, which is not
  /// looking — so a frame later is as early as anything could tell the
  /// difference.
  void _changed() {
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) => notifyListeners());
      return;
    }
    notifyListeners();
  }
}

/// A held [TomCommandScope.claim]: hand the commands back when the screen that
/// claimed them goes away.
class TomClaim {
  TomClaim._(this._scope, this._handlers);

  final TomCommandScope _scope;
  final Map<TomCommand, Future<void> Function()> _handlers;
  bool _held = true;

  /// Idempotent, so a teardown that runs twice cannot pop the claim of the screen
  /// underneath instead.
  void release() {
    if (!_held) return;
    _held = false;
    _scope._unclaim(_handlers);
  }
}

/// The macOS menu bar: what only the system can provide, plus this app's own
/// commands in the menus macOS users look in.
///
/// Installing this *replaces* the whole bar rather than adding to whatever is
/// there. App Kit loads the runner's nib first, whose stock bar is the app menu,
/// Edit, View, Window and an empty Help — the template has no File menu at all —
/// and the engine then installs a bar of its own built from this list. Measured
/// against the release bundle, with a debugger attached to the running app: the
/// five nib items become these five, and each submenu holds item for item what is
/// declared here — so the nib's Edit, View and Window go away along with its Help,
/// and File takes their place. There is no Help here to bring one back: a Help
/// menu is a search field over the app's help book, and there is none
/// (`CFBundleHelpBookName` is unset).
///
/// The nib still has to exist regardless: besides that menu it carries the
/// `MainFlutterWindow` object, wired to the app delegate's outlet, which is what
/// `NSMainNibFile` loads.
///
/// Only ever build this on macOS — [PlatformProvidedMenuItem] throws when
/// serialized on a platform that has no such item, and `defaultTargetPlatform` is
/// what the widget itself switches on (not `Platform.isMacOS`, which is true
/// inside `flutter test` on this machine).
List<PlatformMenu> tomMenus(TomCommandScope scope) => [
  _applicationMenu(),
  _fileMenu(scope),
  _editMenu(),
  _viewMenu(scope),
  _windowMenu(),
];

/// About, Services, Hide, Hide Others, Show All, Quit — asked for by type rather
/// than built here, which is the only way to get the system's own versions. On a
/// real run they arrive named and keyed by the system rather than by this file:
/// About TOM, Services, Hide TOM ⌘H, Hide Others, Show All, Quit TOM ⌘Q — the app
/// name in those titles is the bundle's own, written by the system.
///
/// The application's own commands are *not* here: macOS keeps this menu for the
/// application as a thing, and puts the work under File and View.
PlatformMenu _applicationMenu() => const PlatformMenu(
  label: 'TOM',
  menus: [
    PlatformProvidedMenuItem(type: PlatformProvidedMenuItemType.about),
    PlatformMenuItemGroup(
      members: [
        PlatformProvidedMenuItem(
          type: PlatformProvidedMenuItemType.servicesSubmenu,
        ),
      ],
    ),
    PlatformMenuItemGroup(
      members: [
        PlatformProvidedMenuItem(type: PlatformProvidedMenuItemType.hide),
        PlatformProvidedMenuItem(
          type: PlatformProvidedMenuItemType.hideOtherApplications,
        ),
        PlatformProvidedMenuItem(
          type: PlatformProvidedMenuItemType.showAllApplications,
        ),
      ],
    ),
    PlatformMenuItemGroup(
      members: [
        PlatformProvidedMenuItem(type: PlatformProvidedMenuItemType.quit),
      ],
    ),
  ],
);

/// Making a record, and the two halves of the backup pair.
PlatformMenu _fileMenu(TomCommandScope scope) => PlatformMenu(
  label: 'File',
  menus: [
    _item(scope, TomCommand.addPerson),
    PlatformMenuItemGroup(
      members: [
        _item(scope, TomCommand.exportBackup),
        _item(scope, TomCommand.restoreBackup),
      ],
    ),
    PlatformMenuItemGroup(members: [_item(scope, TomCommand.undoRestore)]),
  ],
);

/// Where you are looking, and how it got there.
PlatformMenu _viewMenu(TomCommandScope scope) => PlatformMenu(
  label: 'View',
  menus: [
    _item(scope, TomCommand.search),
    PlatformMenuItemGroup(
      members: [
        _item(scope, TomCommand.calendarFeeds),
        _item(scope, TomCommand.refreshFeeds),
      ],
    ),
    const PlatformMenuItemGroup(
      members: [
        PlatformProvidedMenuItem(
          type: PlatformProvidedMenuItemType.toggleFullScreen,
        ),
      ],
    ),
  ],
);

/// Undo, Cut, Copy, Paste, Select All — wired to Flutter's own text intents
/// instead of to App Kit.
///
/// App Kit matches a menu item's key equivalent in `performKeyEquivalent:`
/// *before* the key event reaches the Flutter view, so once these items are on
/// the bar, ⌘X, ⌘C, ⌘V, ⌘A and ⌘Z are the menu's to answer: drawn without a
/// handler they would take those keys away from the field being edited. They
/// invoke the same intents `DefaultTextEditingShortcuts` binds, so the field
/// cannot tell the two routes apart.
///
/// Those five keys are all of the Edit menu this app has to answer itself. The
/// runner's `MainMenu.xib` does ship App Kit's whole Edit menu — Find, Spelling
/// and Grammar, Substitutions, Speech, Transformations — and every one of those
/// acts on a responder selector, on whatever App Kit view has focus; in this app
/// that is always the Flutter view, with no responder behind it implementing them.
/// Installing this list replaces that menu along with the rest of the nib's bar
/// (see [tomMenus]), so none of it is on screen to be inert.
///
/// App Kit does append a tail of its own below these six: Writing Tools, AutoFill,
/// Start Dictation… and Emoji & Symbols — measured, and the same set a stock Edit
/// menu shows. Those reach the field through the text input context, which the
/// engine's own text input plugin implements (`insertText:replacementRange:` and
/// friends), rather than through the responder selectors the nib's items needed,
/// which is why they work over a Flutter field. Not asked for here, and nothing
/// here draws them.
PlatformMenu _editMenu() => PlatformMenu(
  label: 'Edit',
  menus: [
    _textItem(
      'Undo',
      LogicalKeyboardKey.keyZ,
      intent: const UndoTextIntent(_editCause),
    ),
    _textItem(
      'Redo',
      LogicalKeyboardKey.keyZ,
      shift: true,
      intent: const RedoTextIntent(_editCause),
    ),
    PlatformMenuItemGroup(
      members: [
        _textItem(
          'Cut',
          LogicalKeyboardKey.keyX,
          intent: CopySelectionTextIntent.cut(_editCause),
        ),
        _textItem(
          'Copy',
          LogicalKeyboardKey.keyC,
          intent: CopySelectionTextIntent.copy,
        ),
        _textItem(
          'Paste',
          LogicalKeyboardKey.keyV,
          intent: const PasteTextIntent(_editCause),
        ),
      ],
    ),
    _textItem(
      'Select All',
      LogicalKeyboardKey.keyA,
      intent: const SelectAllTextIntent(_editCause),
    ),
  ],
);

/// The cause the intents report. Keyboard, because a menu item is a key equivalent
/// the user pressed, and the cause only decides how the selection collapses
/// afterwards.
const SelectionChangedCause _editCause = SelectionChangedCause.keyboard;

/// Minimize, Zoom, Bring All to Front.
///
/// No list of open windows below them, which is what App Kit's Window menu
/// usually keeps: this app has one window, and it restores its own size and
/// position across launches (`MainFlutterWindow`'s frame autosave), so there is
/// nothing to choose from. Nothing gets appended either — a live run leaves the
/// application's windows-menu ivar nil, so App Kit's own window list is never
/// attached to this menu; it holds three items and a separator and no more.
PlatformMenu _windowMenu() => const PlatformMenu(
  label: 'Window',
  menus: [
    PlatformProvidedMenuItem(type: PlatformProvidedMenuItemType.minimizeWindow),
    PlatformProvidedMenuItem(type: PlatformProvidedMenuItemType.zoomWindow),
    PlatformMenuItemGroup(
      members: [
        PlatformProvidedMenuItem(
          type: PlatformProvidedMenuItemType.arrangeWindowsInFront,
        ),
      ],
    ),
  ],
);

/// A command as a menu item: named, tooltiped, keyed, and greyed out when the app
/// knows it cannot honour it.
PlatformMenuItem _item(TomCommandScope scope, TomCommand command) =>
    PlatformMenuItem(
      label: command.label,
      tooltip: command.tooltip,
      shortcut: command.shortcut,
      // `null` is exactly what disables a native item.
      onSelected: scope.available(command) ? () => scope.invoke(command) : null,
    );

PlatformMenuItem _textItem(
  String label,
  LogicalKeyboardKey trigger, {
  bool shift = false,
  required Intent intent,
}) => PlatformMenuItem(
  label: label,
  shortcut: SingleActivator(trigger, meta: true, shift: shift),
  // `onSelected` rather than `onSelectedIntent`: the framework's own path for the
  // latter is `primaryFocus!`, and a menu item can be clicked when nothing in
  // Flutter has focus at all — which is a freshly launched app nobody has clicked
  // in yet.
  onSelected: () => _invokeTextIntent(intent),
);

/// Runs a text-editing intent against whichever field has focus.
///
/// The focused node's own context is where the field's action map is reachable
/// from, because `EditableText` puts its `Actions` outside its `Focus`.
void _invokeTextIntent(Intent intent) {
  final context = FocusManager.instance.primaryFocus?.context;
  if (context == null) return;
  Actions.maybeInvoke(context, intent);
}

/// Puts the commands in front of the user: the native menu bar where the platform
/// has one, and [CallbackShortcuts] wherever the keys still have to be answered in
/// Dart.
///
/// Place it above [MaterialApp] — the app has exactly one, and only one is
/// allowed, since the macOS plugin replaces the whole menu bar rather than adding
/// to it. Put it there and every screen below can read the scope with
/// [maybeOf], which is also how a pushed screen takes over ⌘F without a new
/// constructor parameter.
///
/// The scope is never disposed: an application has one for its whole life, and a
/// disposed one would leave every menu item dead.
class TomCommandLayer extends StatelessWidget {
  const TomCommandLayer({
    super.key,
    required this.commands,
    required this.child,
  });

  final TomCommandScope commands;
  final Widget child;

  /// The scope for screens and dialogs below the layer, or `null` when this tree
  /// has no command layer — which is every screen-only test that pumps a widget
  /// straight into a [MaterialApp].
  ///
  /// Read without registering a dependency, which is what lets a screen call this
  /// from `initState`: claiming commands there is the whole design, and
  /// `dependOnInheritedWidgetOfExactType` throws during `initState` precisely
  /// because it would register one. There is nothing to be notified of anyway —
  /// see [_CommandsProvided.updateShouldNotify].
  static TomCommandScope? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_CommandsProvided>()?.commands;

  @override
  Widget build(BuildContext context) {
    return _CommandsProvided(
      commands: commands,
      // Rebuilt whenever a claim or an availability changes: the menu is a
      // description that has to be sent again, and only its enabled states ever
      // differ between two of them.
      child: ListenableBuilder(
        listenable: commands,
        builder: (context, _) {
          final shortcuts = CallbackShortcuts(
            bindings: commands.bindings,
            child: child,
          );
          if (defaultTargetPlatform != TargetPlatform.macOS) return shortcuts;
          return PlatformMenuBar(menus: tomMenus(commands), child: shortcuts);
        },
      ),
    );
  }
}

class _CommandsProvided extends InheritedWidget {
  const _CommandsProvided({required this.commands, required super.child});

  final TomCommandScope commands;

  /// The scope never changes for a given application, and is listened to
  /// directly instead — see [TomCommandLayer.build]. Which is also why screens
  /// may read it in `initState` at all: nothing is waiting on this widget to
  /// change, so there is no dependency to register — see [TomCommandLayer.maybeOf].
  @override
  bool updateShouldNotify(covariant _CommandsProvided oldWidget) => false;
}
