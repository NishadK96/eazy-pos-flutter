abstract class PrinterSettingsFile {
  Future<void> backup();
  Future<String?> read();
  Future<void> write(String data);
}

PrinterSettingsFile? windowsPrinterFile() => null;
