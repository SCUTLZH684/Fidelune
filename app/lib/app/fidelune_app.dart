import 'package:flutter/material.dart';

import '../ui/fidelune_theme.dart';

class FideluneApp extends StatelessWidget {
  const FideluneApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Fidelune',
      debugShowCheckedModeBanner: false,
      theme: FideluneTheme.light(),
      darkTheme: FideluneTheme.dark(),
      themeMode: ThemeMode.system,
      home: const Scaffold(body: Center(child: Text('Fidelune'))),
    );
  }
}
