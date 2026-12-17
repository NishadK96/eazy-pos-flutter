import 'dart:math' as math;
import 'dart:typed_data';
import 'package:image/image.dart' as img;

// Layout IDs may be shared. Check the owning business as well.
bool usesAnasThermalProfile(
  Map<String, dynamic> manifest, {
  required String? currentBusinessId,
}) {
  if (currentBusinessId != '70') return false;
  final business = manifest['business'];
  final layout = manifest['layout'];
  final spec = manifest['provisional_render'];
  return business is Map &&
      business['id'].toString() == currentBusinessId &&
      layout is Map &&
      layout['id'].toString() == '102' &&
      spec is Map &&
      spec['design_version'] == 'arabic-simple-80mm@1' &&
      spec['paper'] is Map &&
      spec['paper']['paper_width_mm'] == 80;
}

// Sample at 203 dpi for layout 102's 70 x 30 mm contain box.
// The PDF still controls placement and physical size.
Uint8List ditherReceiptLogo(Uint8List png) {
  final source = img.decodePng(png);
  if (source == null) throw const FormatException('Invalid receipt logo');
  final paper = img.Image(width: source.width, height: source.height);
  img.fill(paper, color: img.ColorRgb8(255, 255, 255));
  img.compositeImage(paper, source);
  final dots = img.copyResize(
    paper,
    width: paper.width * 30 > paper.height * 70 ? 559 : null,
    height: paper.width * 30 > paper.height * 70 ? null : 240,
    interpolation: img.Interpolation.average,
  );
  // Bound local density even on sparse lines. A whole-row limit alone
  // allows solid patches that stalled the PSF-307 during the logo.
  final random = math.Random(70);
  for (var y = 0; y < dots.height; y++) {
    for (var x = 0; x < dots.width; x += 2) {
      final left = dots.getPixel(x, y);
      final right = dots.getPixel(math.min(x + 1, dots.width - 1), y);
      final a = 1 - left.luminanceNormalized;
      final b = 1 - right.luminanceNormalized;
      final coverage = (math.max(a, b) * 1.65 - 0.04).clamp(0.0, 1.0);
      final ink = random.nextDouble() < coverage;
      // Keep the second draw even for white pairs. This preserves the exact
      // occupied pairs from the known-good print, including on later rows.
      random.nextDouble();
      if (!ink) {
        left.setRgb(255, 255, 255);
        right.setRgb(255, 255, 255);
        continue;
      }

      // Adjacent pairs point toward each other for two rows, then
      // reverse. Small clusters survive smoothing better than isolated
      // checkerboard dots. Keep the darker side on stroke boundaries.
      final chooseLeft = a == 0 || b == 0 || (a - b).abs() >= 0.04
          ? a > b
          : ((x ~/ 2) + (y ~/ 2)).isOdd;
      left.setRgb(255, 255, 255);
      right.setRgb(255, 255, 255);
      (chooseLeft ? left : right).setRgb(0, 0, 0);
    }
  }
  return img.encodePng(dots);
}
