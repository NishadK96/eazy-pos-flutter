import 'dart:typed_data';

import 'package:pdf/pdf.dart';

// Weak keys keep the geometry tied to this exact single-page Anas PDF.
// Other receipts, kitchen tickets and reflowed documents have no entry.
final receiptLogoBounds = Expando<PdfRect>();

/// Inspect the final 203 dpi RGBA bitmap, after Android's PDF rendering.
/// PDF coordinates start at the bottom left, raster rows at the top left.
void clearLogoHairlines(Uint8List pixels, int width, int height, PdfRect logo) {
  const scale = 203 / PdfPageFormat.inch;
  final top = (height - logo.top * scale).round().clamp(0, height);
  final bottom = (height - logo.bottom * scale).round().clamp(0, height);
  if (bottom - top < 32 || pixels.length != width * height * 4) return;

  bool dark(int x, int y) {
    final i = (y * width + x) * 4;
    return pixels[i + 3] >= 128 && pixels[i + 1] < 235;
  }

  for (final side in [logo.left, logo.right]) {
    final edge = (side * scale).round();
    final start = (edge - 10).clamp(0, width);
    final end = (edge + 11).clamp(0, width);
    for (var x = start; x < end; x++) {
      var ink = 0;
      var isolated = 0;
      for (var y = top; y < bottom; y++) {
        if (!dark(x, y)) continue;
        ink++;
        if ((x < 3 || !dark(x - 3, y)) &&
            (x + 3 >= width || !dark(x + 3, y))) {
          isolated++;
        }
      }
      // Ignore short letter stems and wide, filled artwork.
      if (ink < (bottom - top) * .65 || isolated < ink * .6) continue;
      for (var y = top; y < bottom; y++) {
        if ((x >= 3 && dark(x - 3, y)) ||
            (x + 3 < width && dark(x + 3, y))) continue;
        final row = y * width;
        pixels.fillRange(
          (row + (x - 1).clamp(0, width)) * 4,
          (row + (x + 2).clamp(0, width)) * 4,
          255,
        );
      }
    }
  }
}
