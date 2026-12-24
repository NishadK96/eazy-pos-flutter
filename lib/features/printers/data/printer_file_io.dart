import 'dart:io';
import 'printer_file_stub.dart' as platform;

class PrinterSettingsFile implements platform.PrinterSettingsFile {
  PrinterSettingsFile(this.root);
  final String root;

  File get _file => File('$root/EazyPOS/printers/settings-v1.json');

  @override
  Future<void> backup() async {
    final file = _file;
    if (await file.exists()) {
      await file.copy(
        '${file.path}.${DateTime.now().microsecondsSinceEpoch}.bak',
      );
    }
  }

  @override
  Future<String?> read() async {
    try {
      return await _file.readAsString();
    } on PathNotFoundException {
      return null;
    }
  }

  @override
  Future<void> write(String data) async {
    final file = _file;
    await file.parent.create(recursive: true);
    final temp = File('${file.path}.$pid.tmp');
    await temp.writeAsString(data, flush: true);
    await temp.rename(file.path);
  }
}

PrinterSettingsFile? windowsPrinterFile() {
  if (!Platform.isWindows) return null;
  final root = Platform.environment['LOCALAPPDATA'];
  if (root == null || root.isEmpty) return null;
  return PrinterSettingsFile(root);
}
