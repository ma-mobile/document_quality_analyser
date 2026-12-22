import 'package:document_quality_example/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('shows both ways to pick an image', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: DocumentCheckPage()));
    expect(find.text('Take photo'), findsOneWidget);
    expect(find.text('Choose image'), findsOneWidget);
  });
}
