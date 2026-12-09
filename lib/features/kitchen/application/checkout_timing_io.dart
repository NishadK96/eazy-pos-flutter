import 'dart:io';

import 'package:flutter/foundation.dart';

bool get checkoutTimingEnabled => Platform.isWindows || Platform.isAndroid;

void writeCheckoutTiming(String entry) {
  if (Platform.isAndroid) {
    debugPrint('EazyPosCheckout | $entry');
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
