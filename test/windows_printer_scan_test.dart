import 'dart:io';
import 'package:eazy_pos/features/printers/application/windows_printer_scan_io.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Windows discovery shares a scan and uses queue names as URLs', () async {
    final first = listWindowsPrinters();
    expect(identical(first, listWindowsPrinters()), isTrue);
    final printers = await first;
    for (final printer in printers) {
      expect(printer.url, isNotEmpty);
      expect(printer.name, printer.url);
    }
  }, skip: !Platform.isWindows);
}
