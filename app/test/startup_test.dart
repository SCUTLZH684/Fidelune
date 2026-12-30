import 'package:fidelune/app/fidelune_app.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('starts with the Fidelune carrier screen', (tester) async {
    await tester.pumpWidget(const FideluneApp());

    expect(find.byType(MaterialApp), findsOneWidget);
    expect(find.text('Fidelune'), findsOneWidget);
    expect(find.text('Fidelune CI negative probe'), findsOneWidget);
  });
}
