import 'package:flutter/material.dart';
import 'package:tom/src/rust/api.dart';
import 'package:tom/src/rust/frb_generated.dart';
import 'package:tom/ui/common.dart';
import 'package:tom/ui/home_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init();
  runApp(MyApp(tom: openDefaultTom()));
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
