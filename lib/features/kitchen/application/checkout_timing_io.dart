import 'dart:io';

import 'package:flutter/foundation.dart';

bool get checkoutTimingEnabled =>
    Platform.isWindows ||
    (Platform.isAndroid &&
        const bool.fromEnvironment('CONNECTOR_RECEIPT_PILOT'));

void writeCheckoutTiming(String entry) {
  if (Platform.isAndroid) {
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
