import 'package:flutter/material.dart';

class FideluneApp extends StatelessWidget {
  const FideluneApp({super.key});

  @override
  Widget build(BuildContext context) {
    return const MaterialApp(
      title: 'Fidelune',
      debugShowCheckedModeBanner: false,
      home: Scaffold(body: Center(child: Text('Fidelune'))),
    );
  }
}
