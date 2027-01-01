import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:eazy_pos/features/printers/presentation/print_diagnostics_screen.dart';
import 'package:eazy_pos/features/kitchen/application/print_diagnostics.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('correlates receipt and KOT without sharing raw identifiers', () {
    final tag = PrintDiagnostics.tag('private-order');
    expect(tag, PrintDiagnostics.tag('private-order'));
    expect(tag, isNot(PrintDiagnostics.tag('another-order')));
    expect(PrintDiagnostics.sanitize(
      '$tag | receipt start | destinations=1 aliases_skipped=1 | ticket=private-order'),
      '$tag | receipt start | destinations=1 aliases_skipped=1');
    expect(PrintDiagnostics.sanitize('$tag | 4ms KOT accepted'),
        '$tag | 4ms KOT accepted');
  });
  testWidgets('shows recent timings and shares only on request', (
    tester,
  ) async {
    PackageInfo.setMockInitialValues(
      appName: 'Eazy POS',
      packageName: 'com.eazy.pos',
      version: '1.0.0',
      buildNumber: '97',
      buildSignature: '',
    );
    String? shared;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(PrintDiagnostics.channel, (call) async {
      if (call.method == 'model') return 'SUNMI';
      if (call.method == 'read')
        return '2026-12-19T12:00:00  421ms KOT accepted';
      if (call.method == 'share') shared = call.arguments as String;
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(PrintDiagnostics.channel, null),
    );
    await tester.pumpWidget(const MaterialApp(home: PrintDiagnosticsScreen()));
    await tester.pumpAndSettle();
    expect(
      tester.widget<SelectableText>(find.byType(SelectableText)).data,
      '421ms KOT accepted',
    );
    expect(shared, isNull);
    await tester.tap(find.byIcon(Icons.share_outlined));
    await tester.pumpAndSettle();
    expect(shared, contains('421ms KOT accepted'));
    expect(shared, contains('SUNMI'));
    expect(shared, contains('(97)'));
  });

  test('shares elapsed stages without identifiers or raw errors', () {
    expect(
      PrintDiagnostics.sanitize(
        '2026 | 0ms payment selected | 3ms sale confirmed transaction=1234 | 5ms customer=secret | 9ms USB accepted',
      ),
      '0ms payment selected | 3ms sale confirmed | 9ms USB accepted',
    );
    expect(
      PrintDiagnostics.sanitize(
        'offline KOT failed: exception with private data',
      ),
      'Offline KOT failed',
    );
    expect(PrintDiagnostics.sanitize('sensitive text'), isEmpty);
  });
  test('captures receipt and KOT milestones', () {
    expect(
      PrintDiagnostics.sanitize(
        '3ms SUNMI native 1ms printer state=1 | '
        '10005ms SUNMI native 10003ms job failed: IllegalStateException | '
        '10006ms SUNMI native secret',
      ),
      '3ms SUNMI native 1ms printer state=1 | '
      '10005ms SUNMI native 10003ms job failed: IllegalStateException',
    );
    expect(
      PrintDiagnostics.sanitize(
        '0ms QR included | 7ms Anas logo cache hit | 9ms sunmi raster page 1 encoded natively',
      ),
      '0ms QR included | 7ms Anas logo cache hit | 9ms SUNMI page encoded',
    );
    expect(
      PrintDiagnostics.sanitize(
        'offline KOT accepted total=345ms | 0ms KOT start | 40ms KOT rendered',
      ),
      '0ms KOT start | 40ms KOT rendered | 345ms KOT accepted',
    );
  });
}
