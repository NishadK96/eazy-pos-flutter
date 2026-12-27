import '../theme/font_preferences.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:pdf/widgets.dart' as pw;

abstract final class PdfFonts {
  static FontChoice? _loaded;
  static pw.ThemeData? _theme;
  static pw.Font? _latinRegular;
  static pw.Font? _latinBold;
  static pw.Font? _arabicRegular;
  static pw.Font? _arabicBold;
  static pw.Font? _fallbackRegular;
  static pw.Font? _fallbackBold;

  static Future<pw.ThemeData> arabicTheme() async {
    final cached = _theme;
    final choice = FontPreferences.current.value;
    if (cached != null && _loaded == choice) return cached;
    final english = choice.english ?? 'NotoSans';
    final arabic = choice.arabic ?? 'NotoKufiArabic';
    final regular = pw.Font.ttf(
      await rootBundle.load(FontPreferences.asset(english, false)),
    );
    final bold = pw.Font.ttf(
      await rootBundle.load(FontPreferences.asset(english, true)),
    );
    final arabicRegular = pw.Font.ttf(
      await rootBundle.load(FontPreferences.asset(arabic, false)),
    );
    final arabicBold = pw.Font.ttf(
      await rootBundle.load(FontPreferences.asset(arabic, true)),
    );
    // The PDF shaper can emit isolated Arabic presentation forms that
    // these fonts only map to base letters. Keep a full-coverage fallback.
    final needsFallback = arabic == 'Almarai' || arabic == 'Tajawal';
    Future<pw.Font?> fallback(bool bold) async => needsFallback
        ? pw.Font.ttf(
            await rootBundle.load(
              FontPreferences.asset('NotoSansArabic', bold),
            ),
          )
        : null;
    final fallbackRegular = await fallback(false);
    final fallbackBold = await fallback(true);
    _fallbackRegular = fallbackRegular;
    _fallbackBold = fallbackBold;
    _loaded = choice;
    _latinRegular = regular;
    _latinBold = bold;
    _arabicRegular = arabicRegular;
    _arabicBold = arabicBold;
    return _theme = pw.ThemeData.withFont(
      base: regular,
      bold: bold,
      fontFallback: [
        arabicRegular,
        arabicBold,
        ?fallbackRegular,
        ?fallbackBold,
      ],
    );
  }

  static bool containsArabic(String value) => RegExp(
    r'[\u0600-\u06FF\u0750-\u077F\u08A0-\u08FF\uFB50-\uFDFF\uFE70-\uFEFF]',
  ).hasMatch(value);

  static pw.TextDirection directionFor(String value) =>
      containsArabic(value) ? pw.TextDirection.rtl : pw.TextDirection.ltr;

  static pw.Text text(
    String value, {
    pw.Font? arabicOverride,
    pw.TextStyle? style,
    pw.TextAlign? textAlign,
    int? maxLines,
  }) {
    value = _safePdfText(value);
    final arabic = containsArabic(value);
    final arabicFont = arabicOverride ?? (style?.fontWeight == pw.FontWeight.bold
        ? _arabicBold
        : _arabicRegular);
    final latinFont = style?.fontWeight == pw.FontWeight.bold
        ? _latinBold
        : _latinRegular;
    final resolvedStyle = arabic && arabicFont != null
        ? (style ?? const pw.TextStyle()).copyWith(
            font: arabicFont,
            fontFallback: [
              ?latinFont,
              if (style?.fontWeight == pw.FontWeight.bold)
                ?_fallbackBold
              else
                ?_fallbackRegular,
            ],
          )
        : style;
    return pw.Text(
      value,
      style: resolvedStyle,
      textAlign: textAlign,
      textDirection: directionFor(value),
      maxLines: maxLines,
    );
  }

  /// The JavaScript build of package:bidi can overrun its composition-length
  /// table for canonically decomposable Arabic glyphs. Native builds do not
  /// exhibit the issue. Normalize those glyphs only for web PDF generation so
  /// offline previews remain renderable instead of failing the whole receipt.
  static String _safePdfText(String value) {
    if (!kIsWeb || !containsArabic(value)) return value;
    return value
        .replaceAll(RegExp(r'[\u064B-\u065F\u0670]'), '')
        .replaceAll('آ', 'ا')
        .replaceAll('أ', 'ا')
        .replaceAll('إ', 'ا')
        .replaceAll('ؤ', 'و')
        .replaceAll('ئ', 'ي');
  }

  static pw.Widget bilingual(
    String label, {
    pw.Font? arabicOverride,
    pw.TextStyle? style,
    pw.TextAlign? textAlign,
    pw.CrossAxisAlignment crossAxisAlignment = pw.CrossAxisAlignment.start,
  }) {
    final parts = label.split(RegExp(r'\s+(?:/|\||·)\s+'));
    if (parts.length != 2 ||
        containsArabic(parts.first) == containsArabic(parts.last)) {
      return text(label, style: style, textAlign: textAlign, arabicOverride: arabicOverride);
    }
    return pw.Column(
      crossAxisAlignment: crossAxisAlignment,
      children: [
        for (final part in parts)
          text(part, style: style, textAlign: textAlign, arabicOverride: arabicOverride),
      ],
    );
  }
}
