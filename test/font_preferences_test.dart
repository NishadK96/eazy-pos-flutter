import 'package:eazy_pos/core/theme/app_theme.dart';
import 'package:eazy_pos/core/theme/font_preferences.dart';
import 'package:eazy_pos/core/theme/font_settings.dart';
import 'package:eazy_pos/core/utils/pdf_fonts.dart';
import 'package:eazy_pos/core/utils/arabic_print_font.dart';
import 'package:eazy_pos/features/invoice_layouts/application/connector_receipt_layout.dart';
import 'package:eazy_pos/features/kitchen/application/offline_kitchen_template.dart';
import 'package:eazy_pos/features/printers/application/printer_document_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'connector_receipt_layout_test.dart' show receipt, loadReceiptAsset;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => FontPreferences.current.value = FontPreferences.defaults);
  const both = (english: 'PosRoboto', arabic: 'NotoSansArabic');

  test('restores independent choices and refreshes PDF fonts', () async {
    final initial = await PdfFonts.arabicTheme();
    await FontPreferences.save(both);
    FontPreferences.current.value = FontPreferences.defaults;
    await FontPreferences.load();
    expect(FontPreferences.current.value, both);
    for (final compact in [false, true]) {
      final theme = buildTheme(fonts: both, compact: compact);
      expect(theme.textTheme.bodyMedium!.fontFamily, 'PosRoboto');
      expect(
        theme.textTheme.bodyMedium!.fontFamilyFallback,
        contains('NotoSansArabic'),
      );
    }
    expect(await PdfFonts.arabicTheme(), isNot(same(initial)));
    final html = await embedArabicPrintFont(
      '<head></head><body style=\'font-family: "Noto Kufi Arabic"\'></body>',
    );
    expect(html, contains('PosLatin, PosArabic'));
    expect(
      await PrinterDocumentService.kitchenTicket(
        OfflineKitchenTemplate.sampleJob(businessName: 'مطعم Kitchen'),
      ),
      isNotEmpty,
    );
    await FontPreferences.save((english: 'RobotoCondensed', arabic: null));
    await FontPreferences.load();
    expect(FontPreferences.current.value.arabic, isNull);
    await PdfFonts.arabicTheme();
  });

  for (final family in FontPreferences.arabic.keys) {
    test('renders $family on kitchen tickets and bilingual receipts', () async {
      await FontPreferences.save((english: 'PosRoboto', arabic: family));
      await FontPreferences.load();
      expect(FontPreferences.current.value.arabic, family);
      final ticket = await PrinterDocumentService.kitchenTicket(
        OfflineKitchenTemplate.sampleJob(businessName: 'مطعم الدجاج Kitchen'),
      );
      expect(String.fromCharCodes(ticket.take(5)), '%PDF-');
      final spec = receipt(80)['local_render'] as Map<String, dynamic>;
      spec['contract'] = 'connector-provisional-layout';
      final layout = spec['layout'] as Map<String, dynamic>;
      layout['children'] = [
        for (final weight in ['regular', 'bold'])
          {
            'type': 'text',
            'weight': weight,
            'content': [
              {'literal': 'Chicken برجر دجاج بدون مايونيز'},
            ],
          },
      ];
      final pdf = await ConnectorReceiptLayout.provisional(
        spec,
      ).pdf(loadReceiptAsset);
      expect(String.fromCharCodes(pdf.take(5)), '%PDF-');
    });
  }

  for (final width in [58, 80]) {
    test('custom fonts render on $width mm offline receipts', () async {
      await FontPreferences.save(both);
      final spec = receipt(width)['local_render'] as Map<String, dynamic>;
      spec['contract'] = 'connector-provisional-layout';
      final layout = spec['layout'] as Map<String, dynamic>;
      layout['children'] = [
        {
          'type': 'text',
          'content': [
            {'literal': 'Chicken برجر دجاج'},
          ],
        },
        (layout['children'] as List).first,
      ];
      final pdf = await ConnectorReceiptLayout.provisional(
        spec,
      ).pdf(loadReceiptAsset);
      expect(String.fromCharCodes(pdf.take(5)), '%PDF-');
    });
  }

  testWidgets('preview, save and reset on a narrow display', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: const Scaffold(body: FontSettings()),
      ),
    );
    Future<void> tap(String text) async {
      final target = find.text(text).last;
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    await tap('App & receipt fonts');
    await tap('Automatic');
    await tap('Noto Sans Arabic');
    expect(FontPreferences.current.value, FontPreferences.defaults);
    await tap('Save');
    expect(FontPreferences.current.value, (
      english: null,
      arabic: 'NotoSansArabic',
    ));
    await tap('App & receipt fonts');
    await tap('Reset');
    await tap('Save');
    expect(FontPreferences.current.value, FontPreferences.defaults);
    expect(tester.takeException(), isNull);
  });
}
