import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

// Staging files are never used as an offline catalog or as sale storage.
class PageStore {
  PageStore(String key, {String? root})
    : _folder = Directory(
        '${root ?? Platform.environment['LOCALAPPDATA']!}/EazyPOS/catalog-stage/${sha256.convert(utf8.encode(key))}',
      );
  final Directory _folder;

  File _file(String name) => File('${_folder.path}/$name.json');

  Future<Map<String, dynamic>?> read(String name) async {
    try {
      final file = _file(name);
      final age = DateTime.now().difference(await file.lastModified());
      if (age.isNegative || age > const Duration(minutes: 30)) return null;
      return jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  Future<void> write(String name, Map<String, dynamic> data) async {
    try {
      await _folder.create(recursive: true);
      final file = _file(name);
      final temp = File('${file.path}.tmp');
      await temp.writeAsString(jsonEncode(data));
      await temp.rename(file.path);
    } on FileSystemException {
      // The in-memory retry path still works on read-only or full disks.
    }
  }

  Future<void> clear() async {
    try {
      if (await _folder.exists()) await _folder.delete(recursive: true);
    } on FileSystemException {
      // Staged pages also expire on read.
    }
  }

  Future<void> clearResource(String resource) async {
    try {
      await for (final entry in _folder.list(followLinks: false)) {
        if (entry is File && entry.uri.pathSegments.last.startsWith('$resource-')) {
          await entry.delete();
        }
      }
    } on FileSystemException {
      // Staged pages also expire on read.
    }
  }
}
