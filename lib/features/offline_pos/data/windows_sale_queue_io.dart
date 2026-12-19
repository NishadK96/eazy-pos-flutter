import 'dart:io';

File? _queueFile() {
  // Flutter tests mock SharedPreferences. Never open the cashier's queue
  // from a test process, even when run directly on the Windows register.
  if (!Platform.isWindows || Platform.environment.containsKey('FLUTTER_TEST')) {
    return null;
  }
  final appData = Platform.environment['LOCALAPPDATA'];
  if (appData == null || appData.isEmpty) return null;
  return File('$appData\\Eazy POS\\offline-sale-queue-v1.json');
}

Future<String?> readWindowsSaleQueue() async {
  final file = _queueFile();
  return file != null && await file.exists() ? file.readAsString() : null;
}

Future<bool> writeWindowsSaleQueue(String payload) async {
  final file = _queueFile();
  if (file == null) return false;
  final directory = await file.parent.create(recursive: true);
  final staging = await directory.createTemp('queue-');
  try {
    final temporary = File('${staging.path}\\queue.json');
    await temporary.writeAsString(payload, flush: true);
    await temporary.rename(file.path);
    return true;
  } finally {
    try {
      await staging.delete(recursive: true);
    } on FileSystemException {
      // A temporary directory cleanup failure does not undo a committed sale.
    }
  }
}

bool get useAndroidCheckoutStorage => Platform.isAndroid;
