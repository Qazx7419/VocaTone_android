import 'package:flutter/material.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import 'screens/main_shell.dart';

const appVersion = '1.0.7+8';
const appWindowTitle = 'VocaTone';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    sherpa.initBindings();
  } catch (_) {}
  runApp(const VocaToneApp());
}

class VocaToneApp extends StatelessWidget {
  const VocaToneApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: appWindowTitle,
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        fontFamily: 'Arial',
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF2B6CFF),
          brightness: Brightness.light,
        ),
        scaffoldBackgroundColor: Colors.white,
      ),
      home: const MainShell(),
    );
  }
}
