import 'dart:io';

import 'package:eazy_pos/features/invoice_layouts/application/connector_receipt_layout.dart';
import 'package:eazy_pos/features/invoice_layouts/application/receipt_logo_raster.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

Map<String, dynamic> receipt(int width) {
  final design = 'sup-bilingual-aren-${width}mm';
  return {
    'schema_version': '1.0',
    'state': 'ready',
    'layout': {
      'layout': {'id': 46, 'source_design': design},
    },
    'fiscal': {'qr_payload': 'c2FuaXRpemVkLWZpc2NhbC1wYXlsb2Fk'},
    'local_render': {
      'contract': 'eazyerp.receipt-layout',
      'contract_version': 1,
      'state': 'available',
      'source_design': design,
      'design_version': '$design@1',
      'required_features': ['row', 'repeat', 'money', 'qr'],
      'paper': {
        'profile': 'thermal-$width',
        'paper_width_mm': width,
        'printable_width_mm': width == 58 ? 48 : 72,
        'margins_mm': {'left': 4, 'right': 4, 'top': 2, 'bottom': 2},
      },
      'typography': {
        'color': '#000000',
        'base_size_pt': 8,
        'line_height': 1.25,
        'fonts': {
          'arabic': {
            'assets': {'regular': 'arabic', 'bold': 'arabicBold'},
          },
          'latin': {
            'assets': {'regular': 'latin', 'bold': 'latinBold'},
          },
        },
      },
      'money': {
        'symbol': width == 58
            ? {
                'type': 'image',
                'asset_id': 'currency',
                'width_mm': 2.5,
                'height_mm': 2.5,
              }
            : {'type': 'text', 'text': 'ريال'},
        'symbol_position': 'after',
        'separator': ' ',
        'direction': 'rtl',
        'no_wrap': true,
        'weight': 'bold',
      },
      'assets': [
        for (final id in ['arabic', 'arabicBold', 'latin', 'latinBold'])
          {'id': id, 'kind': 'font', 'required': true},
        if (width == 58) {'id': 'currency', 'kind': 'image', 'required': true},
      ],
      'values': {
        'barcode': 'TEST-58MM-001',
        'lines': [
          {'name': 'قهوة Coffee\nحليب Milk', 'total': '1,234.50'},
        ],
      },
      'layout': {
        'type': 'stack',
        'children': [
          {
            'type': 'repeat',
            'source': 'lines',
            'as': 'line',
            'children': [
              {
                'type': 'row',
                'direction': 'rtl',
                'cells': [
                  {
                    'width_pct': 55,
                    'align': 'right',
                    'children': [
                      {
                        'type': 'text',
                        'direction': 'rtl',
                        'content': [
                          {'value': 'line.name'},
                        ],
                      },
                    ],
                  },
                  {
                    'width_pct': 45,
                    'children': [
                      {
                        'type': 'text',
                        'content': [
                          {'money': 'line.total'},
                        ],
                      },
                    ],
                  },
                ],
              },
            ],
          },
          {
            'type': 'barcode',
            'format': 'code128',
            'value': 'barcode',
            'height_mm': 8,
            'max_width_mm': 48,
            'module_width_mm': 0.26,
            'show_text': false,
          },
          {
            'type': 'box',
            'border': {'style': 'dashed', 'thickness_mm': 0.2, 'radius_mm': 1},
            'children': [
              {
                'type': 'qr',
                'source': 'fiscal.qr_payload',
                'align': 'center',
                'size_mm': 30,
                'quiet_zone_modules': 4,
                'error_correction': 'M',
              },
            ],
          },
        ],
      },
    },
  };
}

Future<Uint8List> loadReceiptAsset(Map<String, dynamic> asset) async {
  final file = switch (asset['id']) {
    'currency' => 'assets/branding/eazy_pos_icon.png',
    'arabic' => 'assets/fonts/NotoKufiArabic-Regular.ttf',
    'arabicBold' => 'assets/fonts/NotoKufiArabic-Bold.ttf',
    'latin' => 'assets/fonts/NotoSans-Regular.ttf',
    _ => 'assets/fonts/NotoSans-Bold.ttf',
  };
  final font = await rootBundle.load(file);
  return font.buffer.asUint8List(font.offsetInBytes, font.lengthInBytes);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final width in [58, 80]) {
    test('renders a ready bilingual receipt at ${width}mm', () async {
      final layout = ConnectorReceiptLayout(receipt(width));
      expect(layout.supports('46', 'thermal_${width}mm'), isTrue);
      expect(layout.supports('50', 'thermal_${width}mm'), isFalse);
      expect(layout.supports('46', 'a4'), isFalse);
      final pdf = await layout.pdf(loadReceiptAsset);
      expect(String.fromCharCodes(pdf.take(5)), '%PDF-');
    });
  }

  test('renders offline SUP 80 mm with bilingual heading and QR', () async {
    final spec = receipt(80)['local_render'] as Map<String, dynamic>;
    spec['contract'] = 'connector-provisional-layout';
    final layout = spec['layout'] as Map<String, dynamic>;
    final rows = layout['children'] as List;
    layout['children'] = [
      {
        'type': 'text',
        'content': [
          {'literal': 'PROVISIONAL - PENDING SYNCHRONIZATION'},
        ],
      },
      rows.first,
      {'type': 'separator', 'style': 'solid', 'thickness_mm': 0.1},
    ];
    final pdf = await ConnectorReceiptLayout.provisional(
      spec,
      phaseOneQr: 'c2FuaXRpemVkLWZpc2NhbC1wYXlsb2Fk',
      useSimplifiedHeading: true,
      offlineLogo: await loadReceiptAsset({'id': 'currency'}),
    ).pdf(loadReceiptAsset);
    expect(String.fromCharCodes(pdf.take(5)), '%PDF-');
  });

  test('Anas logo masks all four edges and ignores logo-only borders', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final spec = receipt(80)['local_render'] as Map<String, dynamic>;
    spec['contract'] = 'connector-provisional-layout';
    spec['assets'] = [
      {'id': 'logo', 'kind': 'image', 'required': true},
    ];
    final ink = img.ColorRgb8(0, 0, 0);
    final source = img.Image(width: 508, height: 240)
      ..clear(img.ColorRgb8(255, 255, 255));
    img.drawRect(source, x1: 0, y1: 0, x2: 507, y2: 239, color: ink);
    img.fillRect(source, x1: 6, y1: 6, x2: 501, y2: 233, color: ink);
    spec['layout'] = {
      'type': 'box',
      'border': {'style': 'solid', 'thickness_mm': 0.4},
      'children': [
        {'type': 'image', 'asset_id': 'logo', 'height_mm': 30},
      ],
    };
    final pdf = await ConnectorReceiptLayout.provisional(
      spec, anasThermal: true,
    ).pdf((_) async => img.encodePng(source));
    final bounds = receiptLogoBounds[pdf]!;
    expect(bounds.left, greaterThan(0));
    expect(bounds.bottom, greaterThan(0));
    expect(bounds.right, lessThan(80 * 72 / 25.4));
    final raw = String.fromCharCodes(pdf);
    final contents = RegExp(r'\bstream\r?\n').allMatches(raw).map((match) {
      final end = raw.indexOf('endstream', match.end);
      if (end < 0) return '';
      try {
        return String.fromCharCodes(zlib.decode(pdf.sublist(match.end, end)));
      } on FormatException {
        return '';
      }
    }).join();
    expect(contents, contains('1 1 1 RG'));
    expect(contents, isNot(contains('0 0 0 RG')));
  });

  test('Anas Android uses a 28 mm logo while keeping compact gaps and QR', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final spec = receipt(80)['local_render'] as Map<String, dynamic>;
    spec['contract'] = 'connector-provisional-layout';
    spec['assets'] = [
      ...spec['assets'] as List,
      {'id': 'logo', 'kind': 'image', 'required': true},
    ];
    final layout = spec['layout'] as Map<String, dynamic>;
    layout['children'] = [
      {'type': 'image', 'asset_id': 'logo', 'height_mm': 30, 'align': 'center'},
      {'type': 'spacer', 'height_mm': 5},
      (layout['children'] as List).first,
    ];
    Future<double> height(bool anas) async {
      final pdf = await ConnectorReceiptLayout.provisional(
        spec,
        anasThermal: anas,
        phaseOneQr: 'c2FuaXRpemVkLWZpc2NhbC1wYXlsb2Fk',
      ).pdf((asset) => loadReceiptAsset(
        asset['id'] == 'logo' ? {'id': 'currency'} : asset,
      ));
      final box = RegExp(r'/MediaBox\s*\[\s*0\s+0\s+[\d.]+\s+([\d.]+)')
          .firstMatch(String.fromCharCodes(pdf))!;
      return double.parse(box[1]!);
    }

    final regular = await height(false);
    final compact = await height(true);
    (layout['children'] as List).removeAt(0);
    final withoutLogo = await height(true);
    expect(compact - withoutLogo, closeTo(28 * 72 / 25.4, 0.1));
    expect(compact, lessThan(regular));
    expect(withoutLogo, greaterThan(76 + 16)); // QR plus its quiet zone.
  });

  test('Android reuses only matching provisional label pixels', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final spec = receipt(80)['local_render'] as Map<String, dynamic>;
    spec['contract'] = 'connector-provisional-layout';
    final layout = spec['layout'] as Map<String, dynamic>;
    Future<bool> render(String label, double size) async {
      layout['children'] = [
        {
          'type': 'text',
          'size_pt': size,
          'content': [
            {'literal': label},
          ],
        },
      ];
      final events = <String>[];
      final pdf = await ConnectorReceiptLayout.provisional(
        spec,
        anasThermal: true,
      ).pdf(loadReceiptAsset, onTiming: events.add);
      expect(String.fromCharCodes(pdf.take(5)), '%PDF-');
      expect(events, containsAllInOrder([
        'receipt assets ready',
        'receipt layout ready',
        'receipt PDF save started',
      ]));
      return events.contains('receipt text reused');
    }

    expect(await render('Total الإجمالي', 12), isFalse);
    expect(await render('Total الإجمالي', 12), isTrue);
    expect(await render('Total الإجمالي', 14), isFalse);
    expect(await render('VAT الضريبة', 12), isFalse);
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    expect(await render('Total الإجمالي', 12), isFalse);
  });

  test('pending receipts and absent required assets cannot render', () async {
    expect(
      ConnectorReceiptLayout(
        receipt(58)..['state'] = 'pending',
      ).supports('46', 'thermal_58mm'),
      isFalse,
    );
    await expectLater(
      ConnectorReceiptLayout(receipt(58)).pdf((_) async => null),
      throwsFormatException,
    );
  });
}
