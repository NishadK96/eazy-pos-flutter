import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';

import '../../invoice_layouts/application/receipt_logo_raster.dart';

/// A timed-out native submission can still print. Do not build up a backlog
/// behind a stalled service or automatically submit the same job again.
class SunmiSubmissionGuard {
  final _uncertain = <Object>{};

  Future<bool?> send(
    Future<bool?> Function() submit, {
    Duration limit = const Duration(seconds: 15),
  }) {
    if (_uncertain.isNotEmpty) {
      throw StateError('SUNMI is still processing a previous job. Check the printer.');
    }
    final job = Object();
    return submit().whenComplete(() => _uncertain.remove(job)).timeout(
      limit,
      onTimeout: () {
        _uncertain.add(job);
        throw StateError('SUNMI did not confirm printing. Check the paper before reprinting.');
      },
    );
  }
}

/// Classic Bluetooth SPP printing for paired ESC/POS receipt printers.
/// The Android side owns the socket; this side renders the existing PDF receipt
/// so online and offline invoices use the same layout and RTL fonts.
class AndroidBluetoothPrinter {
  static final _sunmiGuard = SunmiSubmissionGuard();
  static const urlPrefix = 'bluetooth://';
  static const usbUrlPrefix = 'usb://';
  static const sunmiUrl = 'sunmi://built-in';
  static const _sunmiRaster = MethodChannel('com.eazy.pos/sunmi_raster');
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

  static const _channel = MethodChannel('com.eazy.pos/bluetooth_printer');

  static bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static bool handles(Printer printer) =>
      printer.url.startsWith(urlPrefix) ||
      printer.url.startsWith(usbUrlPrefix) ||
      printer.url == sunmiUrl;

  // Native and Bluetooth discovery can expose the same internal printer.
  // Never collapse arbitrary external printers based on a shared name.
  static bool isInnerAlias(Printer printer) =>
      printer.url.startsWith(urlPrefix) &&
      const {'innerprinter', 'sunmiinnerprinter', 'sunmibuiltinprinter'}
          .contains(printer.name.toLowerCase().replaceAll(RegExp(r'[ _-]'), ''));

  static List<Printer> uniqueDestinations(Iterable<Printer> printers) {
    final byUrl = {for (final printer in printers) printer.url: printer};
    if (byUrl.containsKey(sunmiUrl)) {
      byUrl.removeWhere((_, printer) => isInnerAlias(printer));
    }
    return byUrl.values.toList(growable: false);
  }

  static Future<bool> hasSunmiPrinter() async =>
      supported && await _channel.invokeMethod<bool>('hasSunmiPrinter') == true;

  static Future<bool> usbConnected(String url) async =>
      supported && url.startsWith(usbUrlPrefix) &&
      await _channel.invokeMethod<bool>('usbPrinterConnected', {
        'address': url.substring(usbUrlPrefix.length),
      }) == true;

  static Future<bool> openSunmiDrawer() async =>
      supported && await _channel.invokeMethod<bool>('openSunmiDrawer') == true;

  static Future<List<Printer>> availablePrinters({bool rescan = false}) async {
    if (!supported) return const [];
    final devices = await _channel.invokeListMethod<Map<Object?, Object?>>(
      rescan ? 'rescanDirectPrinters' : 'listPairedPrinters',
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
                ? 'USB (ESC/POS) · Detected at last scan'
                : 'Paired Bluetooth (ESC/POS)',
          ),
    ];
  }

  static Future<List<Printer>> pairedPrinters() => availablePrinters();

  static Future<String> usbDiscoveryMessage() async {
    final status = await _channel.invokeMethod<String>('usbDiscoveryStatus');
    return switch (status) {
      'unsupported' => 'This tablet does not report USB host support.',
      'empty' => 'Android detects no USB device. Check printer power, the USB data cable and the OTG adapter, then scan again.',
      'no_endpoint' => 'Android detects USB devices but none has a writable printer connection. Check the printer’s USB mode and scan again.',
      'connected' => 'A USB printer just connected. Scan again to select it.',
      _ => 'No direct printer found. Connect a USB printer or pair a Bluetooth printer, then scan again.',
    };
  }

  static Future<bool> printPdf(
    Printer printer,
    Uint8List pdf, {
    required PdfPageFormat format,
    void Function(String)? onTiming,
  }) async {
    if (!supported || !handles(printer)) {
      throw StateError(
        'This direct printer is only supported in the Android app.',
      );
    }
    final usb = printer.url.startsWith(usbUrlPrefix);
    final sunmi = printer.url == sunmiUrl;
    final address = sunmi
        ? ''
        : printer.url.substring(usb ? usbUrlPrefix.length : urlPrefix.length);
    final width = format.width < 70 * PdfPageFormat.mm ? 384 : 576;
    final output = BytesBuilder(copy: false)..add([0x1b, 0x40]);
    var pages = 0;
    if (sunmi) onTiming?.call('sunmi PDF raster started');
    await for (final page in Printing.raster(pdf, dpi: 203)) {
      if (sunmi) onTiming?.call('sunmi raster page ${pages + 1} ready');
      if (sunmi) {
        final bounds = receiptLogoBounds[pdf];
        if (pages == 0 && bounds != null) {
          clearLogoHairlines(page.pixels, page.width, page.height, bounds);
        }
        final encoded = await _encodeSunmiPage(page, width);
        if (encoded != null && encoded.isNotEmpty) {
          output.add(encoded);
          pages++;
          onTiming?.call('sunmi raster page $pages encoded natively');
          continue;
        }
      }
      final pixels = page.pixels;
      final raster = sunmi
          ? img.Image.fromBytes(
              width: page.width,
              height: page.height,
              bytes: pixels.buffer,
              bytesOffset: pixels.offsetInBytes,
              numChannels: 4,
              order: img.ChannelOrder.rgba,
            )
          : img.decodePng(await page.toPng());
      if (raster == null)
        throw StateError(
          'Could not render the receipt for Bluetooth printing.',
        );
      final cropped = trimTrailingWhitespace(raster);
      final bitmap = strengthenThermalBitmap(
        fitToThermalCanvas(cropped, width),
      );
      output.add(rasterCommands(bitmap));
      pages++;
      if (sunmi) onTiming?.call('sunmi raster page $pages encoded');
    }
    if (pages == 0) throw StateError('The receipt has no printable pages.');
    // Feed past the cutter. Built-in SUNMI printers use the native cutPaper call
    // after this entire job. USB and Bluetooth use the ESC/POS cut below.
    output.add([
      0x0a,
      0x0a,
      0x0a,
      if (!sunmi) ...[0x1d, 0x56, 0x00],
    ]);
    if (sunmi) onTiming?.call('sunmi service submission started');
    final transport = sunmi ? 'SUNMI' : usb ? 'USB' : 'Bluetooth';
    onTiming?.call('$transport submission');
    void reportNativeTrace(Object? trace) {
      if (trace is! List) return;
      for (final stage in trace.whereType<String>()) {
        onTiming?.call('SUNMI native $stage');
      }
    }
    Future<bool?> submit() async {
      final result = await _channel.invokeMethod<Object>('printBytes', {
        'transport': sunmi ? 'sunmi' : (usb ? 'usb' : 'bluetooth'),
        'address': address,
        'bytes': output.takeBytes(),
        if (sunmi) 'returnSunmiTrace': true,
      });
      if (result is Map) {
        reportNativeTrace(result['trace']);
        return result['printed'] == true;
      }
      return result == true;
    }
    try {
      final printed = sunmi ? await _sunmiGuard.send(submit) : await submit();
      if (sunmi) onTiming?.call('sunmi service submission returned');
      onTiming?.call(printed == true ? '$transport accepted' : '$transport failed');
      return printed == true;
    } on PlatformException catch (error) {
      if (sunmi) reportNativeTrace(error.details);
      if (sunmi && error.code.startsWith('SUNMI_STATE_')) {
        onTiming?.call('SUNMI failed ${error.code}');
        throw StateError(error.message ?? 'Check the SUNMI printer.');
      }
      onTiming?.call('$transport failed');
      rethrow;
    } catch (_) {
      onTiming?.call('$transport failed');
      rethrow;
    }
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
  static Uint8List rasterCommands(img.Image bitmap, {double threshold = 0.66}) {
    final bytesPerRow = (bitmap.width + 7) ~/ 8;
    final output = BytesBuilder(copy: false);
    for (var top = 0; top < bitmap.height; top += 128) {
      final rows = (bitmap.height - top).clamp(0, 128);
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
      final pixels = Uint8List(bytesPerRow * rows);
      for (var y = 0; y < rows; y++) {
        for (var x = 0; x < bitmap.width; x++) {
          final pixel = bitmap.getPixel(x, top + y);
          final dark =
              pixel.aNormalized >= 0.5 && pixel.luminanceNormalized < threshold;
          if (dark) pixels[y * bytesPerRow + (x >> 3)] |= 0x80 >> (x & 7);
        }
      }
      output.add(pixels);
    }
    return output.takeBytes();
  }
}
