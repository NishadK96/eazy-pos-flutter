import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

bool get _enabled => Platform.isWindows && !Platform.environment.containsKey('FLUTTER_TEST');

File _cacheFile(Directory root, String key) =>
    File('${root.path}/${sha256.convert(utf8.encode(key))}.json');

Future<Directory> _cacheDirectory() async =>
    Directory('${(await getApplicationSupportDirectory()).path}/cache-v1');

Future<String?> readWindowsCache(String key) async {
  if (!_enabled) return null;
  try {
    final file = _cacheFile(await _cacheDirectory(), key);
    return await file.exists() ? await file.readAsString() : null;
  } on FileSystemException {
    return null;
  }
}

Future<void> _replace(File file, String value) async {
  final staging = await file.parent.createTemp('pending-');
  try {
    final temp = File('${staging.path}/data.json');
    await temp.writeAsString(value, flush: true);
    await temp.rename(file.path);
  } finally {
    try {
      await staging.delete();
    } on FileSystemException {
      // Cleanup can wait if Windows still has the directory open.
    }
  }
}

Future<bool> writeWindowsCache(String key, String value) async {
  if (!_enabled) return false;
  final root = await _cacheDirectory();
  await root.create(recursive: true);
  await _replace(_cacheFile(root, key), value);
  return true;
}

Future<void> migrateWindowsCaches() async {
  if (!_enabled) return;
  try {
    final support = await getApplicationSupportDirectory();
    await compute(migrateCacheFiles, support.path);
  } on Exception catch (error) {
    debugPrint('Windows cache migration deferred (${error.runtimeType})');
  }
}

// Run before SharedPreferences loads its in-memory copy. Only move cache
// entries. The original preferences file remains intact until all copies verify.
Future<void> migrateCacheFiles(String path) async {
  final file = File('$path/shared_preferences.json');
  if (!await file.exists() || await file.length() < 1024 * 1024) return;
  final original = await file.readAsString();
  final entries = jsonDecode(original) as Map<String, dynamic>;
  final keys = entries.keys.where((key) =>
      key.startsWith('flutter.startup.catalog.v1.') ||
      key.startsWith('flutter.offline_invoice_layout_v2_bundle_') ||
      key.startsWith('flutter.issued_receipt_asset_v1_')).toList();
  if (keys.isEmpty) return;
  final root = await Directory('$path/cache-v1').create(recursive: true);
  for (final key in keys) {
    final value = entries[key];
    if (value is! String) continue;
    final target = _cacheFile(root, key.substring('flutter.'.length));
    await _replace(target, value);
    if (await target.readAsString() != value) throw const FormatException('Cache copy failed');
    entries.remove(key);
  }
  if (await file.readAsString() != original) return;
  await _replace(file, jsonEncode(entries));
}
