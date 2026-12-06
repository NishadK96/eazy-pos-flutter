import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';

class WindowsRawThermalPrinter {
  static bool get supported => false;

  static Future<Uint8List> rasterize(
    Uint8List pdf, {
    required PdfPageFormat format,
    void Function(String)? onTiming,
  }) async =>
      throw UnsupportedError('Windows thermal printing is unavailable.');

  static Future<bool> submit(
    Printer printer,
    String name,
    Uint8List bytes,
  ) async => false;
}
