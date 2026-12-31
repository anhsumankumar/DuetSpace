import 'package:flutter/material.dart';

import 'screens/connect_screen.dart';
import 'services/native_stream_bridge.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ChaloDisplayApp());
}

class ChaloDisplayApp extends StatelessWidget {
  const ChaloDisplayApp({super.key});

  @override
  Widget build(BuildContext context) {
    final bridge = NativeStreamBridge();
    return MaterialApp(
      title: 'ChaloDisplay',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        colorSchemeSeed: const Color(0xFF38BDF8),
        useMaterial3: true,
      ),
      home: ConnectScreen(bridge: bridge),
    );
  }
}
