import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:printing/printing.dart';
import 'package:win32/win32.dart';

// The printing plugin runs EnumPrinters on the Windows platform thread.
// A disconnected print server can hold that thread for several minutes.
Future<List<Printer>>? _pending;

Future<List<Printer>> listWindowsPrinters() =>
    _pending ??= Isolate.run(_enumerate).whenComplete(() {
      _pending = null;
    });

List<Printer> _enumerate() => using((arena) {
  const flags = PRINTER_ENUM_LOCAL | PRINTER_ENUM_CONNECTIONS;
  final needed = arena<Uint32>();
  final count = arena<Uint32>();
  final ok = EnumPrinters(flags, nullptr, 2, nullptr, 0, needed, count);
  if (needed.value == 0) {
    if (ok == 0) throw StateError('Printer enumeration failed');
    return <Printer>[];
  }
  final size = needed.value;
  final buffer = arena<Uint8>(size);
  if (EnumPrinters(flags, nullptr, 2, buffer, size, needed, count) == 0) {
    throw StateError('Printer enumeration failed');
  }
  final length = arena<Uint32>();
  GetDefaultPrinter(nullptr, length);
  String? defaultName;
  if (length.value > 0) {
    final value = arena<Uint16>(length.value).cast<Utf16>();
    if (GetDefaultPrinter(value, length) != 0)
      defaultName = value.toDartString();
  }
  String? read(Pointer<Utf16> p) => p == nullptr ? null : p.toDartString();
  final result = <Printer>[];
  final entries = buffer.cast<PRINTER_INFO_2>();
  for (var i = 0; i < count.value; i++) {
    final info = entries[i];
    // Same exclusions as printing: paused, error, offline, not available.
    if ((info.Status & (0x1 | 0x2 | 0x80 | 0x1000)) != 0) continue;
    final name = read(info.pPrinterName);
    if (name == null || name.isEmpty) continue;
    result.add(
      Printer(
        url: name,
        name: name,
        model: read(info.pDriverName),
        location: read(info.pLocation),
        comment: read(info.pComment),
        isDefault: name == defaultName,
      ),
    );
  }
  return result;
});
