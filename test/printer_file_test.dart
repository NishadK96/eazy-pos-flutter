import 'dart:convert';
import 'dart:io';
import 'package:eazy_pos/features/printers/data/printer_file_io.dart';
import 'package:eazy_pos/features/printers/data/printer_settings_repository.dart';
import 'package:eazy_pos/features/printers/domain/printer_settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const key = 'eazy_pos_printer_settings_v1';
  late PrinterSettingsFile file;
  late PrinterSettingsRepository repo;
  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('printer_repo_test');
    addTearDown(() => dir.delete(recursive: true));
    file = PrinterSettingsFile(dir.path);
    repo = PrinterSettingsRepository(file: file);
  });

  test(
    'migrates the printer without changing the original preferences',
    () async {
      final legacy = jsonEncode(
        const PrinterSettings().copyWith(defaultPrinterUrl: 'Desk').toJson(),
      );
      SharedPreferences.setMockInitialValues({
        key: legacy,
        'queue': 'preserve',
      });
      expect((await repo.load()).defaultPrinterUrl, 'Desk');
      expect(await file.read(), legacy);
      await repo.clear();
      expect((await repo.load()).defaultPrinterUrl, isNull);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(key), legacy);
      expect(prefs.getString('queue'), 'preserve');
    },
  );

  test(
    'independent saves survive invalid shared data and rapid changes',
    () async {
      SharedPreferences.setMockInitialValues({key: 7});
      await expectLater(repo.load(), throwsFormatException);
      await Future.wait([
        for (final url in ['A', 'B', 'C'])
          repo.save(const PrinterSettings().copyWith(defaultPrinterUrl: url)),
      ]);
      expect(
        (await PrinterSettingsRepository(file: file).load()).defaultPrinterUrl,
        'C',
      );
      expect((await SharedPreferences.getInstance()).get(key), 7);
    },
  );

  test('damaged settings are backed up before recovery', () async {
    await file.write('broken');
    await expectLater(repo.load(), throwsFormatException);
    await file.backup();
    await repo.save(const PrinterSettings());
    final backup = Directory(file.root)
        .listSync(recursive: true)
        .whereType<File>()
        .singleWhere((f) => f.path.endsWith('.bak'));
    expect(await backup.readAsString(), 'broken');
  });
}
