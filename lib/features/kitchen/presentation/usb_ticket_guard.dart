import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

class UsbTicketGuard {
  static final _active = <String>{};

  static Future<void> send(
    List<String> identity, {
    required bool needsCheck,
    Future<bool> Function()? confirm,
    required Future<void> Function(Future<void> Function() reserve) submit,
  }) async {
    final key =
        'usb_kot_v1_${sha256.convert(utf8.encode(jsonEncode(identity)))}';
    if (!_active.add(key))
      throw StateError('This kitchen ticket is already being sent.');
    try {
      final prefs = await SharedPreferences.getInstance();
      if (needsCheck || prefs.containsKey(key)) {
        if (confirm == null || !await confirm()) {
          throw StateError(
            'No ticket sent. Check the kitchen first. If missing, open Previous orders and print the kitchen ticket.',
          );
        }
      }
      // Persist before the first possible USB write. Neither a disconnect nor
      // an ERP acknowledgement failure proves the printer received nothing.
      await submit(() async {
        if (!await prefs.setBool(key, true)) {
          throw StateError('Could not save the USB ticket reservation.');
        }
      });
    } finally {
      _active.remove(key);
    }
  }
}
