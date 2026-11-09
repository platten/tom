import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:tom/src/rust/api.dart';
import 'package:tom/src/rust/frb_generated.dart';
import 'package:tom/ui/common.dart';
import 'package:tom/ui/home_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init(externalLibrary: _bundledBridge());
  runApp(MyApp(tom: openDefaultTom()));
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
  const MyApp({super.key, required this.tom});

  final Tom tom;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'TOM',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.teal),
      ),
      home: TomHome(tom: tom),
    );
  }
}
