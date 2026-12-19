import 'dart:io';
import 'print_diagnostics.dart';

import 'package:flutter/foundation.dart';

bool get checkoutTimingEnabled =>
    Platform.isWindows ||
    (Platform.isAndroid &&
        const bool.fromEnvironment('CONNECTOR_RECEIPT_PILOT'));

void writeCheckoutTiming(String entry) {
  if (Platform.isAndroid) {
    PrintDiagnostics.record(entry);
    debugPrint('EAZY_RECEIPT_TIMING $entry');
    return;
  }
  try {
    File(
      '${Directory.systemTemp.path}/eazy-pos-print-timing.log',
    ).writeAsStringSync('$entry\n', mode: FileMode.append);
  } on FileSystemException {
    debugPrint(entry);
  }
}
