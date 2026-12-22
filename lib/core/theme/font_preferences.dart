import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

typedef FontChoice = ({String? english, String? arabic});

abstract final class FontPreferences {
  static const english = {
    'NotoSans': 'Noto Sans',
    'PosRoboto': 'Roboto',
    'RobotoCondensed': 'Roboto Condensed',
  };
  static const arabic = {
    'NotoKufiArabic': 'Noto Kufi Arabic',
    'NotoSansArabic': 'Noto Sans Arabic',
    'NotoNaskhArabic': 'Noto Naskh Arabic',
    'Amiri': 'Amiri',
    'Almarai': 'Almarai',
    'Tajawal': 'Tajawal',
  };
  static const defaults = (english: null, arabic: null);
  static final current = ValueNotifier<FontChoice>(defaults);
  static const _key = 'pos.fonts.v1';

  static String asset(String family, bool bold) =>
      'assets/fonts/${family == 'PosRoboto' ? 'Roboto' : family}-${bold ? 'Bold' : 'Regular'}.ttf';

  static Future<void> load() async {
    try {
      final values = (await SharedPreferences.getInstance()).getStringList(
        _key,
      );
      if (values == null || values.length != 2) return;
      current.value = (
        english: english.containsKey(values.first) ? values.first : null,
        arabic: arabic.containsKey(values.last) ? values.last : null,
      );
    } catch (_) {
      // A damaged preference must never prevent access to checkout.
      current.value = defaults;
    }
  }

  static Future<void> save(FontChoice choice) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setStringList(_key, [
      choice.english ?? '',
      choice.arabic ?? '',
    ])) {
      throw StateError('Font preferences could not be saved.');
    }
    current.value = choice;
  }
}
