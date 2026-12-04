import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_scanner_saas/main.dart';

void main() {
  testWidgets('App renders Home Dashboard and switches tabs without crashing', (WidgetTester tester) async {
    await tester.pumpWidget(const PdfScannerSaaSApp());
    expect(find.text('Scan & Manage PDFs'), findsOneWidget);
    expect(find.text('Scan Doc'), findsOneWidget);
    expect(find.text('Open PDF'), findsOneWidget);

    await tester.tap(find.text('Tools'));
    await tester.pumpAndSettle();
    expect(find.text('View / Read'), findsOneWidget);
    expect(find.text('Organize (Offline)'), findsOneWidget);

    await tester.tap(find.text('Cloud AI'));
    await tester.pumpAndSettle();
    expect(find.text('Cloud AI & OCR'), findsOneWidget);

    await tester.tap(find.text('Pro'));
    await tester.pumpAndSettle();
    expect(find.text('Pro SaaS Plan'), findsOneWidget);
  });

  testWidgets('Server URL dialog opens cleanly', (WidgetTester tester) async {
    await tester.pumpWidget(const PdfScannerSaaSApp());
    await tester.tap(find.byIcon(Icons.settings_ethernet));
    await tester.pumpAndSettle();
    expect(find.text('Backend Server URL'), findsOneWidget);
    expect(find.text('Save & Test'), findsOneWidget);
  });
}
