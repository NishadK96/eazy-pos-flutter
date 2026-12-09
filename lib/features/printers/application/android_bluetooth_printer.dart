import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';

/// Classic Bluetooth SPP printing for paired ESC/POS receipt printers.
/// The Android side owns the socket; this side renders the existing PDF receipt
/// so online and offline invoices use the same layout and RTL fonts.
class AndroidBluetoothPrinter {
  static const urlPrefix = 'bluetooth://';
  static const usbUrlPrefix = 'usb://';
  static const sunmiUrl = 'sunmi://built-in';
  static const _channel = MethodChannel('com.eazy.pos/bluetooth_printer');
  static const _sunmiRaster = MethodChannel('com.eazy.pos/sunmi_raster');

  static bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static bool handles(Printer printer) =>
      printer.url.startsWith(urlPrefix) ||
      printer.url.startsWith(usbUrlPrefix) ||
      printer.url == sunmiUrl;

  static Future<bool> hasSunmiPrinter() async {
    if (!supported) return false;
    try {
      return await _channel.invokeMethod<bool>('hasSunmiPrinter') == true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  static Future<List<Printer>> availablePrinters() async {
    if (!supported) return const [];
    final devices = await _channel.invokeListMethod<Map<Object?, Object?>>(
      'listPairedPrinters',
    );
    return [
      for (final device in devices ?? const <Map<Object?, Object?>>[])
        if ((device['address'] as String?)?.isNotEmpty == true)
          Printer(
            url:
                (device['transport']?.toString() == 'usb'
                    ? usbUrlPrefix
                    : urlPrefix) +
                device['address'].toString(),
            name: (device['name'] as String?)?.trim().isNotEmpty == true
                ? device['name'] as String
                : device['transport']?.toString() == 'usb'
                ? 'USB printer'
                : 'Bluetooth printer',
            model: device['transport']?.toString() == 'usb'
                ? 'Connected USB (ESC/POS)'
                : 'Paired Bluetooth (ESC/POS)',
          ),
    ];
  }

  static Future<List<Printer>> pairedPrinters() => availablePrinters();

  static Future<bool> printPdf(
    Printer printer,
    Uint8List pdf, {
    required PdfPageFormat format,
  }) async {
    if (!supported || !handles(printer)) {
      throw StateError(
        'This direct printer is only supported in the Android app.',
      );
    }
    final usb = printer.url.startsWith(usbUrlPrefix);
    final sunmi = printer.url == sunmiUrl;
    final timing = sunmi ? (Stopwatch()..start()) : null;
    final address = sunmi
        ? ''
        : printer.url.substring(usb ? usbUrlPrefix.length : urlPrefix.length);
    final width = format.width < 70 * PdfPageFormat.mm ? 384 : 576;
    final output = BytesBuilder(copy: false)..add([0x1b, 0x40]);
    var pages = 0;
    var encodingUs = 0;
    var nativePages = 0;
    await for (final page in Printing.raster(pdf, dpi: 203)) {
      final beforeEncoding = timing?.elapsedMicroseconds;
      final native = sunmi ? await _encodeSunmiPage(page, width) : null;
      if (native != null) nativePages++;
      output.add(native ?? encodePdfRaster(page, width));
      if (beforeEncoding != null) {
        encodingUs += timing!.elapsedMicroseconds - beforeEncoding;
      }
      pages++;
    }
    if (pages == 0) throw StateError('The receipt has no printable pages.');
    // Feed past the cutter and request a full cut. Printers without an
    // automatic cutter safely ignore the final GS V command.
    output.add([
      0x0a,
      0x0a,
      0x0a,
      if (!sunmi) ...[0x1d, 0x56, 0x00],
    ]);
    final bytes = output.takeBytes();
    final preparationUs = timing?.elapsedMicroseconds;
    final printed = await _channel.invokeMethod<bool>('printBytes', {
      'transport': sunmi ? 'sunmi' : (usb ? 'usb' : 'bluetooth'),
      'address': address,
      'bytes': bytes,
    });
    if (timing != null) {
      debugPrint(
        'EazyPosSunmi | PDF raster ${(preparationUs! - encodingUs) ~/ 1000}ms | '
        'thermal encoding ${encodingUs ~/ 1000}ms | '
        'native submission ${(timing.elapsedMicroseconds - preparationUs) ~/ 1000}ms | '
        'pages=$pages native_pages=$nativePages bytes=${bytes.length} accepted=${printed == true}',
      );
    }
    return printed == true;
  }

  static Future<Uint8List?> _encodeSunmiPage(PdfRaster page, int width) async {
    try {
      return await _sunmiRaster.invokeMethod<Uint8List>('encode', {
        'pixels': page.pixels,
        'width': page.width,
        'height': page.height,
        'targetWidth': width,
      });
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @visibleForTesting
  static Uint8List encodePdfRaster(PdfRaster page, int targetWidth) {
    var pixels = page.pixels;
    var width = page.width;
    var height = page.height;
    const boundsCutoff = 0.96 * 255;
    var bottom = height - 1;
    while (bottom >= 0) {
      final row = bottom * width * 4;
      var x = 0;
      while (x < width && !_isInk(pixels, row + x * 4, boundsCutoff)) {
        x++;
      }
      if (x < width) break;
      bottom--;
    }

    var left = width;
    var right = -1;
    for (var y = bottom; y >= 0 && (left > 0 || right < width - 1); y--) {
      final row = y * width * 4;
      // Only scan outside the ink bounds we have already found.
      for (var x = 0; x < left; x++) {
        if (_isInk(pixels, row + x * 4, boundsCutoff)) {
          left = x;
          break;
        }
      }
      for (var x = width - 1; x > right; x--) {
        if (_isInk(pixels, row + x * 4, boundsCutoff)) {
          right = x;
          break;
        }
      }
    }

    var contentWidth = 0;
    if (right >= 0) {
      left = (left - 8).clamp(0, width - 1);
      right = (right + 8).clamp(left, width - 1);
      height = (bottom + 33).clamp(1, height);
      contentWidth = right - left + 1;
      if (contentWidth > targetWidth) {
        final crop = img.Image.fromBytes(
          width: contentWidth,
          height: height,
          bytes: pixels.buffer,
          bytesOffset: pixels.offsetInBytes + left * 4,
          rowStride: width * 4,
          order: img.ChannelOrder.rgba,
        );
        final resized = img.copyResize(
          crop,
          width: targetWidth,
          interpolation: img.Interpolation.linear,
        );
        pixels = resized.getBytes(order: img.ChannelOrder.rgba);
        width = contentWidth = resized.width;
        height = resized.height;
        left = 0;
      }
    }

    final padding = (targetWidth - contentWidth) ~/ 2;
    return _rasterBlocks(targetWidth, height, (top, rows, bytesPerRow) {
      final block = Uint8List(bytesPerRow * rows);
      for (var y = 0; y < rows; y++) {
        var source = ((top + y) * width + left) * 4;
        for (var x = 0; x < contentWidth; x++, source += 4) {
          if (_isInk(pixels, source, 0.76 * 255)) {
            final dest = x + padding;
            block[y * bytesPerRow + (dest >> 3)] |= 0x80 >> (dest & 7);
          }
        }
      }
      return block;
    });
  }

  static bool _isInk(Uint8List pixels, int offset, double cutoff) {
    if (pixels[offset + 3] < 128) return false;
    final red = pixels[offset];
    final green = pixels[offset + 1];
    final blue = pixels[offset + 2];
    if (red == green && red == blue) return red < cutoff;
    return red * 0.299 + green * 0.587 + blue * 0.114 < cutoff;
  }

  /// Removes the unused fixed-height PDF area below the last visible element.
  ///
  /// PDF invoice layouts are commonly rendered on a tall page. Sending that
  /// entire white bitmap to a roll printer wastes paper before the cut. Keep a
  /// small physical margin (roughly 4 mm at 203 DPI) after the content instead.
  static img.Image trimTrailingWhitespace(img.Image bitmap) {
    var lastInkRow = -1;
    for (var y = bitmap.height - 1; y >= 0 && lastInkRow < 0; y--) {
      for (var x = 0; x < bitmap.width; x++) {
        final pixel = bitmap.getPixel(x, y);
        if (pixel.aNormalized >= 0.5 && pixel.luminanceNormalized < 0.96) {
          lastInkRow = y;
          break;
        }
      }
    }

    if (lastInkRow < 0) return bitmap;
    final croppedHeight = (lastInkRow + 33).clamp(1, bitmap.height);
    if (croppedHeight == bitmap.height) return bitmap;
    return img.copyCrop(
      bitmap,
      x: 0,
      y: 0,
      width: bitmap.width,
      height: croppedHeight,
    );
  }

  /// Fits a PDF raster to the printer without shrinking its text by default.
  ///
  /// An 80 mm PDF raster is about 639 dots wide at 203 DPI, while a common
  /// 80 mm thermal mechanism exposes 576 printable dots. The PDF normally has
  /// enough blank side margin to account for that difference. Remove only the
  /// blank margin and center the native-size content on the printer canvas.
  /// Resize only when the measured inked content itself is wider than the
  /// mechanism, preventing clipping for genuinely full-width templates.
  static img.Image fitToThermalCanvas(img.Image bitmap, int targetWidth) {
    var firstInkColumn = bitmap.width;
    var lastInkColumn = -1;
    for (var x = 0; x < bitmap.width; x++) {
      for (var y = 0; y < bitmap.height; y++) {
        final pixel = bitmap.getPixel(x, y);
        if (pixel.aNormalized >= 0.5 && pixel.luminanceNormalized < 0.96) {
          firstInkColumn = firstInkColumn < x ? firstInkColumn : x;
          lastInkColumn = x;
          break;
        }
      }
    }

    if (lastInkColumn < 0) {
      return img.Image(width: targetWidth, height: bitmap.height)
        ..clear(img.ColorRgb8(255, 255, 255));
    }

    // Preserve roughly 1 mm of the PDF's original blank margin on each side.
    const retainedMarginDots = 8;
    final cropLeft = (firstInkColumn - retainedMarginDots).clamp(
      0,
      bitmap.width - 1,
    );
    final cropRight = (lastInkColumn + retainedMarginDots).clamp(
      cropLeft,
      bitmap.width - 1,
    );
    final content = img.copyCrop(
      bitmap,
      x: cropLeft,
      y: 0,
      width: cropRight - cropLeft + 1,
      height: bitmap.height,
    );

    if (content.width > targetWidth) {
      return img.copyResize(
        content,
        width: targetWidth,
        interpolation: img.Interpolation.linear,
      );
    }
    if (content.width == targetWidth) return content;

    final canvas = img.Image(
      width: targetWidth,
      height: content.height,
      numChannels: 4,
    )..clear(img.ColorRgba8(255, 255, 255, 255));
    return img.compositeImage(
      canvas,
      content,
      dstX: (targetWidth - content.width) ~/ 2,
    );
  }

  /// Converts the fitted receipt into printer-native black and white dots.
  ///
  /// Resizing a PDF raster introduces grey edge pixels. If those pixels are
  /// left for the printer's firmware to interpret, fine Arabic strokes and
  /// small bold text print noticeably lighter than the PDF preview. Resolve
  /// them here with a thermal-friendly cutoff so every transmitted ink pixel
  /// is an unambiguous, full-density black dot.
  static img.Image strengthenThermalBitmap(img.Image bitmap) {
    final output = img.Image(
      width: bitmap.width,
      height: bitmap.height,
      numChannels: 4,
    );
    for (var y = 0; y < bitmap.height; y++) {
      for (var x = 0; x < bitmap.width; x++) {
        final pixel = bitmap.getPixel(x, y);
        final isPaper = pixel.aNormalized < 0.5;
        final value = isPaper || pixel.luminanceNormalized >= 0.76 ? 255 : 0;
        output.setPixelRgba(x, y, value, value, value, 255);
      }
    }
    return output;
  }

  /// GS v 0 raster blocks, capped so portable printers need little buffer.
  static Uint8List rasterCommands(img.Image bitmap) =>
      _rasterBlocks(bitmap.width, bitmap.height, (top, rows, bytesPerRow) {
        final pixels = Uint8List(bytesPerRow * rows);
        for (var y = 0; y < rows; y++) {
          for (var x = 0; x < bitmap.width; x++) {
            final pixel = bitmap.getPixel(x, top + y);
            final dark =
                pixel.aNormalized >= 0.5 && pixel.luminanceNormalized < 0.66;
            if (dark) pixels[y * bytesPerRow + (x >> 3)] |= 0x80 >> (x & 7);
          }
        }
        return pixels;
      });

  static Uint8List _rasterBlocks(
    int width,
    int height,
    Uint8List Function(int top, int rows, int bytesPerRow) encodeRows,
  ) {
    final bytesPerRow = (width + 7) ~/ 8;
    final output = BytesBuilder(copy: false);
    for (var top = 0; top < height; top += 128) {
      final rows = (height - top).clamp(0, 128);
      output.add([
        0x1d,
        0x76,
        0x30,
        0x00,
        bytesPerRow & 0xff,
        (bytesPerRow >> 8) & 0xff,
        rows & 0xff,
        (rows >> 8) & 0xff,
      ]);
      output.add(encodeRows(top, rows, bytesPerRow));
    }
    return output.takeBytes();
  }
}
