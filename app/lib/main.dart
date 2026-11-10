import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:tom/commands.dart';
import 'package:tom/feed_refresh.dart';
import 'package:tom/src/rust/api.dart';
import 'package:tom/src/rust/frb_generated.dart';
import 'package:tom/ui/common.dart';
import 'package:tom/ui/home_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init(externalLibrary: _bundledBridge());
  final tom = openDefaultTom();
  // Read before the refresher is built, rather than corrected afterwards: the
  // schedule is what the app does from its first second, and constructing one at
  // the default hour and then telling it otherwise would start a startup pass at
  // a time nobody chose.
  final feeds = FeedRefresher(
    tom: tom,
    policy: FeedRefreshPolicy.stored(tom.feedRefreshMinutes()),
  );
  // One for the whole run, and never disposed: the menu bar is not a widget that
  // goes away with a screen, and a scope nobody holds would leave every item in
  // it dead.
  final commands = TomCommandScope();
  runApp(MyApp(tom: tom, feeds: feeds, commands: commands));
  // Started here rather than inside a widget, and after runApp rather than
  // before it: the schedule is the app's, not any screen's, so a widget test
  // that pushes a screen must never find itself fetching over the network.
  feeds.start();
}

/// When running from an .app bundle, the *Embed Rust bridge* build phase has
/// placed the dylib at Contents/Frameworks/libtom_bridge.dylib; open it
/// directly instead of hoping the default loader guesses that path. Outside
/// a bundle this returns null and flutter_rust_bridge's default loader takes
/// over (the dev-loop paths from the README).
ExternalLibrary? _bundledBridge() {
  if (!Platform.isMacOS) return null;
  final contents = File(Platform.resolvedExecutable).parent.parent.path;
  final dylib = File('$contents/Frameworks/libtom_bridge.dylib');
  return dylib.existsSync() ? ExternalLibrary.open(dylib.path) : null;
}

class MyApp extends StatelessWidget {
  const MyApp({
    super.key,
    required this.tom,
    required this.feeds,
    required this.commands,
  });

  final Tom tom;

  /// Created in `main`, disposed by `TomHome` — the same arrangement as the
  /// database handle itself, which `main` opens and the home screen disposes.
  final FeedRefresher feeds;

  /// Created in `main` and never disposed. Above `MaterialApp` rather than below
  /// it, because there is one menu bar for the application and it must be able to
  /// answer a key before any screen exists to answer it.
  final TomCommandScope commands;

  @override
  Widget build(BuildContext context) {
    return TomCommandLayer(
      commands: commands,
      child: MaterialApp(
        title: 'TOM',
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: Colors.teal),
        ),
        home: TomHome(tom: tom, feeds: feeds),
      ),
    );
  }
}
