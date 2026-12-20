import 'dart:math' as math;
import 'dart:typed_data';
import 'package:eazy_pos/features/invoice_layouts/application/receipt_logo_raster.dart';
import 'package:pdf/pdf.dart';
import 'package:eazy_pos/features/invoice_layouts/application/receipt_logo_dither.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  test('SUNMI removes inset hairlines only beside the fitted logo', () {
    const width = 640;
    const height = 900;
    const pt = 72 / 203;
    final pixels = Uint8List(width * height * 4)..fillRange(0, width * height * 4, 255);
    int offset(int x, int y) => (y * width + x) * 4;
    void ink(int x, int y) {
      final i = offset(x, y);
      pixels.fillRange(i, i + 3, 0);
    }
    for (var y = 100; y < 320; y++) {
      ink(71, y);
      ink(568, y);
      if (y > 210) ink(561, y);
    }
    ink(568, 500);
    clearLogoHairlines(pixels, width, height,
        PdfRect(66 * pt, 580 * pt, 508 * pt, 220 * pt));
    for (var y = 100; y < 320; y++) {
      expect(pixels[offset(71, y)], 255);
      expect(pixels[offset(568, y)], 255);
      if (y > 210) expect(pixels[offset(561, y)], 0);
    }
    expect(pixels[offset(568, 500)], 0);
  });

  test('Compact profile checks ownership, design and width across businesses', () {
    Map<String, dynamic> manifest(
      Object id, {
      int layout = 102,
      int width = 80,
      String design = 'arabic-simple-80mm@1',
    }) => {
      'business': {'id': id},
      'layout': {'id': layout},
      'provisional_render': {
        'design_version': design,
        'paper': {'paper_width_mm': width},
      },
    };
    bool matchesProfile(Map<String, dynamic> data) =>
        usesAnasThermalProfile(data, currentBusinessId: '70');
    for (final id in ['3', '', null]) {
      expect(usesAnasThermalProfile(manifest(70), currentBusinessId: id), isFalse);
    }
    expect(matchesProfile(manifest(70)), isTrue);
    expect(matchesProfile(manifest('70')), isTrue);
    expect(matchesProfile(manifest(3)), isFalse);
    expect(matchesProfile(manifest(70, layout: 46)), isTrue);
    expect(usesAnasThermalProfile(manifest(3, layout: 50), currentBusinessId: '3'), isTrue);
    expect(matchesProfile(manifest(70, width: 58)), isFalse);
    expect(
      matchesProfile(manifest(70, design: 'sup-bilingual-aren-80mm@1')),
      isFalse,
    );
    expect(matchesProfile({}), isFalse);
  });

  test('screen preserves the occupied pairs of the successful print', () {
    final src = img.Image(width: 508, height: 240);
    for (final p in src) {
      final v = (p.x * 7 + p.y * 13) % 256;
      p.setRgb(v, v, v);
    }
    final logo = img.decodePng(ditherReceiptLogo(img.encodePng(src)))!;
    final baseline = math.Random(70);
    for (var y = 0; y < src.height; y++) {
      for (var x = 0; x < src.width; x += 2) {
        final a = 1 - src.getPixel(x, y).luminanceNormalized;
        final b = 1 - src.getPixel(x + 1, y).luminanceNormalized;
        final occupied =
            baseline.nextDouble() < (math.max(a, b) * 1.65 - 0.04).clamp(0, 1);
        baseline.nextDouble();
        final sum = logo.getPixel(x, y).r + logo.getPixel(x + 1, y).r;
        if (sum != (occupied ? 255 : 510)) fail('Ink changed at ($x, $y)');
      }
    }
  });

  test('removes logo side rules without clipping touching letters', () {
    final src = img.Image(width: 508, height: 240)
      ..clear(img.ColorRgb8(255, 255, 255));
    for (var y = 0; y < 240; y++) {
      src.setPixelRgb(0, y, 0, 0, 0);
      src.setPixelRgb(506, y, 80, 80, 80);
      src.setPixelRgb(507, y, 80, 80, 80);
    }
    for (final x in [0, 496]) {
      img.fillRect(src, x1: x, x2: x + 11, y1: 150, y2: 180,
          color: img.ColorRgb8(0, 0, 0));
    }
    final logo = img.decodePng(ditherReceiptLogo(img.encodePng(src)))!;
    expect([logo.width, logo.height], [508, 240]);
    for (final x in [0, 506]) {
      for (var y = 0; y < 240; y++) {
        final pair = logo.getPixel(x, y).r + logo.getPixel(x + 1, y).r;
        expect(pair, y >= 150 && y <= 180 ? 255 : 510);
      }
    }
  });

  test('narrow dark strokes stay locally screened', () {
    final src = img.Image(width: 508, height: 240)
      ..clear(img.ColorRgb8(255, 255, 255));
    img.fillRect(
      src,
      x1: 20,
      y1: 10,
      x2: 60,
      y2: 210,
      color: img.ColorRgb8(0, 0, 0),
    );
    final logo = img.decodePng(ditherReceiptLogo(img.encodePng(src)))!;
    for (var x = 20; x < 60; x += 2) {
      expect(logo.getPixel(x, 100).r + logo.getPixel(x + 1, 100).r, 255);
    }
  });

  test(
    'black logo keeps aspect and ink limit, transparent paper stays white',
    () {
      final src = img.Image(width: 508, height: 240, numChannels: 4);
      img.fillRect(
        src,
        x1: 0,
        y1: 0,
        x2: 507,
        y2: 119,
        color: img.ColorRgba8(0, 0, 0, 255),
      );
      final png = img.encodePng(src);
      final bytes = ditherReceiptLogo(png);
      expect(ditherReceiptLogo(png), bytes);
      final result = img.decodePng(bytes)!;
      expect([result.width, result.height], [508, 240]);
      for (int y = 0; y < 240; y++) {
        var ink = 0;
        for (int x = 0; x < 508; x++) {
          if (result.getPixel(x, y).r == 0) ink++;
        }
        expect(ink, y < 120 ? 254 : 0);
      }
    },
  );
}
