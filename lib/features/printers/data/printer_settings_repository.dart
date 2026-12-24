import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../domain/printer_settings.dart';
import 'printer_file_stub.dart' if (dart.library.io) 'printer_file_io.dart';

class PrinterSettingsRepository {
  PrinterSettingsRepository({this.file});
  factory PrinterSettingsRepository.forPlatform() =>
      PrinterSettingsRepository(file: windowsPrinterFile());

  final PrinterSettingsFile? file;
  static const _key = 'eazy_pos_printer_settings_v1';
  Future<void> _writes = Future.value();
  int _revision = 0;

  PrinterSettings _decode(String value) =>
      PrinterSettings.fromJson(jsonDecode(value) as Map<String, dynamic>);

  Future<PrinterSettings> load() async {
    final revision = _revision;
    await _writes;
    final saved = await file?.read();
    if (saved != null) return _decode(saved);
    final legacy = (await SharedPreferences.getInstance()).get(_key);
    if (legacy == null) return const PrinterSettings();
    if (file == null) {
      try {
        return _decode(legacy as String);
      } catch (_) {
        return const PrinterSettings();
      }
    }
    if (legacy is! String) {
      throw const FormatException('Invalid printer settings');
    }
    final settings = _decode(legacy);
    // Keep the old entry intact. A late read must not overwrite a newer choice.
    if (revision == _revision) {
      try {
        await _write(legacy);
      } catch (_) {
        // Existing selections remain usable even when migration cannot write.
      }
    }
    return settings;
  }

  Future<void> _write(String data) {
    _revision++;
    final next = _writes.then((_) => file!.write(data));
    _writes = next.catchError((Object _) {});
    return next;
  }

  Future<void> save(PrinterSettings settings) async {
    final data = jsonEncode(settings.toJson());
    if (file != null) return _write(data);
    if (!await (await SharedPreferences.getInstance()).setString(_key, data)) {
      throw StateError('Printer settings could not be saved');
    }
  }

  Future<void> clear() async {
    // Store explicit defaults so an old selection cannot return on restart.
    if (file != null) return save(const PrinterSettings());
    await (await SharedPreferences.getInstance()).remove(_key);
  }
}
